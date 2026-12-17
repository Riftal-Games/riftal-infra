#!/usr/bin/env bash
# Builds the release image (spec 016, acceptance criterion 3): the core image
# pinned by images/core-image.sha plus the eighteen production phars in
# /opt/riftal/plugins, under an immutable tag on the local daemon. Nothing is
# pushed anywhere. The script plugins of SHIPPED_PLUGINS and CAPTURE_SCRIPT go
# in the same place, and a build without the latter is refused.
# The resource packs and their resource_packs.yml go in
# /opt/riftal/resource_packs, and org.riftal.resource-packs names each pack's
# sha256. Each plugin config in /opt/riftal/plugin_data is its source without
# whole-line comments and with the database host and schema blank
# (bake_config), and a source that would keep a dev value is refused.
#
#   release-image.sh <directory holding the built phars>
#
#   GAME_COMMIT         required, the full riftal-game sha the phars and
#                       GRANTS_SQL were built from
#   GRANTS_SQL          required, the grants.sql of that commit
#   MIGRATIONS_DIR      required, riftal-game's lib/resources/sql/migrations/ at
#                       that commit, holding at least one .sql file
#   RELEASE_IMAGE       image name without its tag, default riftal/pocketmine-mp
#   BACKUP_IMAGE        the ops image's name without its tag, default riftal/backup
#   RELEASE_DATE        UTC date in the tag, default today
#   LEVEL_LOCKS_DIR     where the <zone>.lock.json files are read, default
#                       designer/levels of the checkout, where each lock must
#                       be tracked at HEAD. A directory named here is read as
#                       it is, for the self-tests, and is not checked.
#   LEVEL_VOLUME_PREFIX prefix of the daemon's level build volumes, default
#                       riftal_smoke_level_
#
# The image also carries designer/world_index.json at /etc/riftal, every zone
# with a lock at /etc/riftal/levels/<zone>, and the boot scripts and digest
# list start-release.sh applies at /opt/riftal/boot (ADR 043), beside the
# restart gate and the ping the image's healthcheck runs (ADR 045). It carries
# designer/pit's index, mine position sets and manifest at /etc/riftal/pit, and
# the build is refused when they differ from that manifest. Each zone is
# copied out of its build volume through the pinned core image, and the build
# is refused, naming the zone, before docker build when the volume is missing,
# its manifest's content_sha256 differs from the lock's, its tree does not hash
# to its manifest's tree_sha256, or the lock's core_image is not the pinned
# image's config digest on this daemon. The labels org.riftal.world-index-sha256 and
# org.riftal.levels (<zone>=<content_sha256>:<tree_sha256>, comma separated)
# record them.
#
# The image records GAME_COMMIT and the sha256 of GRANTS_SQL in the labels
# org.riftal.game-commit and org.riftal.grants-sha256, which
# grants-revoke-check.sh reads to verify the file an operator supplies for the
# tag, and the riftal-infra commit in org.riftal.infra-commit. The file itself
# is in the ops image, not this one.
#
# The same run builds the ops image first, under the same tag string, from the
# same checkout (ADR 045 item 1): the image images/backup/Dockerfile builds plus
# the layer images/release/Dockerfile.backup adds. The layer holds /opt/riftal/ops,
# the HOST_SCRIPTS with the runbooks and the zone locks, /opt/riftal/sql, holding
# MIGRATIONS_DIR and GRANTS_SQL, and /opt/riftal/ops.sha256, a sha256sum list of
# every file in both. Its labels org.riftal.infra-commit, game-commit and
# grants-sha256 equal this image's, and it adds org.riftal.migrations-sha256 and
# org.riftal.ops-sha256. This image's org.riftal.backup-image is the ops image's
# id, since the base floats and the tag alone does not fix the bytes. The build
# is refused, naming the script, when a top-level .sh of deploy/, migrations/ or
# images/ is on neither or both of HOST_SCRIPTS and NOT_CARRIED_SCRIPTS.
#
# The feedback worker (spec 040, ADR 067) is in /opt/riftal/feedback-worker: the
# tracked files of images/feedback-worker but its tests and self-test, and a
# vendor/ that composer installs from the committed lock, without development
# packages, plugins or scripts, in a throwaway container of the pinned core
# image, less the test directories and PHPUnit files that a dependency's
# archive carries (standard-webhooks ships every language's). The image has no
# composer. org.riftal.feedback-worker is the sha256 of
# that whole tree, vendor/ included. Nothing in the image starts the worker, and
# it reads its phar from /opt/riftal/plugins/RiftalFeedback.phar.
#
# The image's own layers are six tars, packed by pack_layers in the order the
# layers change least first: the levels, the resource packs, the feedback
# worker, the plugins, the scripts and the plugin configs. Each tar has root as
# owner, 0755 on every directory and one fixed modification time, so building
# the same files again gives the same layer digests.
#
# The tag is <date>-core<first 7 of the pinned pmmp-core sha>-game<first 7 of
# GAME_COMMIT>-infra<first 7 of the riftal-infra HEAD>, so it follows every
# input that changes the image. The commit, the Dockerfile and the core pin
# are all read from the checkout holding this script. The build is refused
# when that checkout is not the top of a git work tree of its own with a HEAD,
# when git cannot report its status, or when a tracked file in it differs from
# HEAD: the commit would not describe what was built. A tag that already
# exists is refused, never rebuilt, so a tag names one image on the daemon
# that built it, for as long as the tag exists there.
#
# Sourcing this file sets errexit, nounset and pipefail in the caller, sources
# images/core-image.sh and defines SCRIPT_DIR, release_tag, infra_commit,
# REQUIRED_PHARS, SHIPPED_PLUGINS, CAPTURE_SCRIPT, BOOT_SCRIPTS, HOST_SCRIPTS,
# NOT_CARRIED_SCRIPTS, plugin_config, bake_config, classify_scripts,
# bake_levels, bake_ops, bake_feedback_worker, build_ops_image and main. It
# builds nothing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/../images/core-image.sh"

REQUIRED_PHARS=(
  RiftalCustody.phar RiftalAccounts.phar contracts.phar RiftalEffects.phar
  RiftalMines.phar RiftalRanks.phar RiftalCells.phar RiftalEconomy.phar
  RiftalGangs.phar RiftalRiots.phar RiftalPlots.phar RiftalAnvil.phar
  RiftalLogo.phar RiftalItems.phar RiftalRares.phar RiftalWelcome.phar
  RiftalEnchants.phar RiftalFeedback.phar
)

# Script plugins read from images/plugins in this repository. The phars come
# from riftal-game; these are riftal-infra's own. RiftalHeartbeat.php writes
# the heartbeat restart/raknet-ping.php requires, so without it the image's
# healthcheck never passes. Without RiftalNetherNetTimeout.php a first join
# fails while the client asks whether to trust the server. Without
# RiftalDifficulty.php a level that stores another difficulty hungers and heals
# differently from the rest. Without RiftalPitTime.php the level named pit runs
# through its night, close to black.
SHIPPED_PLUGINS=(RiftalDownstreamLimit.php RiftalHeartbeat.php RiftalNetherNetTimeout.php RiftalDifficulty.php RiftalPitTime.php)

# The script plugin a backup run needs on every instance (ADR 015). Its sha256
# is recorded in org.riftal.phars, beside the phars' (ADR 045).
CAPTURE_SCRIPT=RiftalCapture.php

# What start-release.sh and the image's healthcheck run from /opt/riftal/boot,
# byte for byte the files the dev stack and CI run from images/plugins.
BOOT_SCRIPTS=(deliver-world-index.sh deliver-pit-index.sh seed-levels.sh level-args.sh
  restart/boot-gate.sh restart/raknet-ping.php)

# The scripts an operator runs on a host, which the ops image carries, and
# wipe-lib.sh, which wipe-volumes.sh and wipe-check.sh source.
HOST_SCRIPTS=(
  deploy/backup.sh deploy/backup-loop.sh deploy/restore.sh deploy/wipe.sh
  deploy/wipe-volumes.sh deploy/wipe-check.sh deploy/wipe-lib.sh deploy/binlog-check.sh
  deploy/custody-alert-check.sh deploy/grants-revoke-check.sh
  deploy/write-latency-probe.sh deploy/write-latency-check.sh deploy/rare-census.sh
  deploy/feedback-report.sh deploy/riftal-deploy.sh
  migrations/run-migrations.sh images/loads-check.sh
)

# The scripts no host runs: CI only (ADR 027), or run on the building daemon.
# instance-levels-check.sh reads every definition and lock; a boot applies its
# per-definition rule from level-args.sh in the release image.
NOT_CARRIED_SCRIPTS=(
  deploy/bot-proofs.sh deploy/capture-proofs.sh deploy/instance-levels-check.sh
  deploy/ops-image-selftest.sh deploy/release-image.sh deploy/release-fixture.sh
  deploy/binlog-selftest.sh deploy/custody-alert-check-selftest.sh deploy/rare-census-selftest.sh
  deploy/grants-revoke-check-selftest.sh deploy/instance-levels-check-selftest.sh
  deploy/level-replace-selftest.sh deploy/release-image-selftest.sh
  deploy/release-start-selftest.sh deploy/restore-selftest.sh deploy/selftest.sh
  deploy/wipe-selftest.sh deploy/wipe-volumes-selftest.sh
  deploy/write-latency-probe-selftest.sh deploy/write-latency-selftest.sh
  deploy/transfer-images.sh deploy/transfer-images-selftest.sh deploy/level-venue.sh
  deploy/level-venue-selftest.sh deploy/image-config-digest-selftest.sh
  deploy/rollback-check.sh deploy/rollback-selftest.sh migrations/selftest.sh
  images/core-image.sh images/core-image-selftest.sh
  images/custody-selftest.sh images/devtools-image.sh images/dump-login-selftest.sh
  images/items-selftest.sh
  images/refresh-riftal-game-snapshot.sh images/resource-pack-selftest.sh
  deploy/alpha-selftest.sh deploy/alpha-selftest-lib.sh deploy/alpha-selftest-lib-selftest.sh
  deploy/secrets-check.sh deploy/secrets-selftest.sh
  deploy/history-credential-check.sh deploy/history-credential-selftest.sh
  deploy/release-rehearsal.sh deploy/release-rehearsal-lib.sh deploy/release-rehearsal-selftest.sh
  deploy/riftal-deploy-selftest.sh deploy/deploy-rehearsal.sh deploy/deploy-rehearsal-selftest.sh
  deploy/registry-push.sh deploy/registry-push-selftest.sh deploy/layer-pack-selftest.sh
)

# The composer that installs the feedback worker's vendor/. Its hash is the one
# images/feedback-worker/selftest.sh checks, so the tests and the image run the
# same installer.
COMPOSER_VERSION=2.8.12
COMPOSER_SHA256=f446ea719708bb85fcbf4ef18def5d0515f1f9b4d703f6d820c9c1656e10a2f2

# Shell for the build container. A download from GitHub that times out is the
# one failure a second try fixes. Composer deletes the downloads of a failed
# try, so a try fetches only the packages still missing through its cache, which
# sits under /tmp of this throwaway container and is shared with no other build.
# RETRY_STEP is the first wait in seconds, and each wait is that much
# longer than the last; three downloads at once keep a slow link from timing out.
COMPOSER_RETRY='
export COMPOSER_MAX_PARALLEL_HTTP=3
retry() {
  n=1
  until "$@"; do
    [ "$n" -lt 5 ] || return 1
    echo "try $n of 5 failed, waiting $((n * ${RETRY_STEP:-10})) s" >&2
    sleep $((n * ${RETRY_STEP:-10}))
    n=$((n + 1))
  done
}
'

# $1 UTC date as YYYY-MM-DD, $2 the pinned pmmp-core sha, $3 the riftal-game
# commit, $4 the riftal-infra commit, each a full 40-character sha. Prints the
# tag, or a message on stderr and returns 1.
release_tag() {
  local date="$1" label sha
  if ! [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    printf 'date "%s" is not YYYY-MM-DD\n' "$date" >&2
    return 1
  fi
  for label in core:"$2" game:"$3" infra:"$4"; do
    sha="${label#*:}"
    if ! [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
      printf '%s sha "%s" is not a full 40-character sha\n' "${label%%:*}" "$sha" >&2
      return 1
    fi
  done
  printf '%s-core%s-game%s-infra%s\n' "$date" "${2:0:7}" "${3:0:7}" "${4:0:7}"
}

# $1 the riftal-infra checkout. Prints its HEAD sha, or a message on stderr and
# returns 1 when it is not the top of its own git work tree with a commit, when
# git cannot report its status, or when a tracked file differs from that commit.
# Git looks in parent directories, so a directory inside another repository
# would otherwise name that repository's commit. Untracked files are not inputs
# to the build.
infra_commit() {
  local dir="$1" sha top real status
  if ! sha="$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null)"; then
    printf '%s is not a git checkout with a commit; the riftal-infra commit cannot be named: %s\n' \
      "$dir" "$(git -C "$dir" rev-parse --verify HEAD 2>&1 >/dev/null)" >&2
    return 1
  fi
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top=""
  real="$(cd "$dir" && pwd -P)"
  if [ -z "$top" ] || [ "$(cd "$top" && pwd -P)" != "$real" ]; then
    printf '%s is not the top of its own git work tree; the riftal-infra commit cannot be named\n' "$dir" >&2
    return 1
  fi
  if ! status="$(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null)"; then
    printf 'git status failed in %s, so it cannot be shown clean: %s\n' \
      "$dir" "$(git -C "$dir" status --porcelain --untracked-files=no 2>&1 >/dev/null)" >&2
    return 1
  fi
  if [ -n "$status" ]; then
    printf '%s has tracked changes since %s; commit them before building\n' "$dir" "$sha" >&2
    return 1
  fi
  printf '%s\n' "$sha"
}

# $1 a plugin name. Prints the source bake_config reads for it: the dev stack's
# config, except for RiftalRiots, whose dev stack config is the database section
# alone, the copy of riftal-game's own.
plugin_config() {
  local images="$SCRIPT_DIR/../images/plugins"
  case "$1" in
    RiftalAccounts) printf '%s\n' "$images/RiftalAccounts.config.yml" ;;
    RiftalRiots) printf '%s\n' "$SCRIPT_DIR/../images/release/config/RiftalRiots.config.yml" ;;
    RiftalMines) printf '%s\n' "$images/instance-only/RiftalMines.config.yml.template" ;;
    *) printf '%s\n' "$images/instance-only/$1.config.yml" ;;
  esac
}

# $1 a plugin config source, $2 the file to write. Writes the source without
# its whole-line comments, which describe the dev stack, and with the database
# host and schema blank for start-release.sh to fill in. A comment is told by
# its first character alone, so a block or multi-line scalar would lose its
# lines starting with #. Writes nothing, prints an ::error:: and returns 1
# unless the result holds one host line and one schema line in the form
# start-release.sh rewrites, no riftal_dev and no password but "". Every
# command checks its own status, since the caller's test turns errexit off.
bake_config() {
  local src="$1" dest="$2" out key found passwords
  if ! out="$(sed -e '/^[[:space:]]*#/d' -e 's/^  host: .*/  host: ""/' -e 's/^  schema: .*/  schema: ""/' "$src")"; then
    printf '::error::%s cannot be read\n' "$src"
    return 1
  fi
  for key in host schema; do
    found="$(grep -c "^  $key: " <<<"$out")" || true
    if [ "$found" != 1 ]; then
      printf '::error::%s holds %s "  %s: " lines, and a release config holds exactly one\n' "$src" "$found" "$key"
      return 1
    fi
  done
  if grep -qF riftal_dev <<<"$out"; then
    printf '::error::%s names riftal_dev beyond its comments and schema line\n' "$src"
    return 1
  fi
  passwords="$(grep -iE "(^|[[:space:]{,])[\"']?password[\"']?[[:space:]]*:" <<<"$out")" || true
  if [ -n "$passwords" ] && grep -qvE '^[[:space:]]*password: ""[[:space:]]*$' <<<"$passwords"; then
    printf '::error::%s holds a password other than "", and a release image carries none\n' "$src"
    return 1
  fi
  if ! printf '%s\n' "$out" >"$dest"; then
    printf '::error::%s cannot be written\n' "$dest"
    return 1
  fi
}

# $1 a level manifest, $2 the key. Prints the one hex digest the build wrote on
# its own line, nothing when the key is missing or repeated: the parse
# seed-levels.sh makes at boot.
manifest_digest() {
  local found
  found="$(sed -n "s/^ *\"$2\": *\"\\([0-9a-f]\\{64\\}\\)\",\\{0,1\\} *\$/\\1/p" "$1")"
  if [ "$(printf '%s' "$found" | grep -c .)" -eq 1 ]; then
    printf '%s' "$found"
  fi
}

# $1 an image reference. Prints sha256:<hex> of the image's config blob, read
# from a docker save. .Id is that digest on a classic graphdriver and the
# manifest digest on a containerd store, and a level lock records the config
# digest (ADR 009 item 11), so ids are never compared as the daemon reports them.
image_config_digest() {
  local tmp cfg sum
  tmp="$(mktemp -d)" || return 1
  if ! docker image save -o "$tmp/image.tar" "$1"; then
    rm -rf "$tmp"
    return 1
  fi
  cfg="$(tar -xOf "$tmp/image.tar" manifest.json | jq -r 'if type == "array" and length == 1 then .[0].Config else empty end')" || cfg=""
  if [ -z "$cfg" ] || ! sum="$(tar -xOf "$tmp/image.tar" "$cfg" | sha256sum | cut -d' ' -f1)" || ! [[ "$sum" =~ ^[0-9a-f]{64}$ ]]; then
    rm -rf "$tmp"
    printf '::error::image %s: no config blob can be read from its docker save
' "$1" >&2
    return 1
  fi
  rm -rf "$tmp"
  printf 'sha256:%s
' "$sum"
}

# $1 a level folder. Prints the tree hash seed-levels.sh checks it against.
tree_sha256() {
  (
    cd "$1"
    find . -type f ! -path ./level-manifest.json -printf '%P\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d' ' -f1
  )
}

# $1 zone, $2 the locks directory, $3 the volume prefix, $4 an empty directory
# to copy the level folder into. Prints "<content_sha256>:<tree_sha256>", or an
# ::error:: naming the zone, and returns 1. CORE_IMAGE is set.
bake_level() {
  local zone="$1" lock="$2/$1.lock.json" vol="$3$1" dest="$4"
  local named want_content want_core core_id content tree odd got

  if ! [[ "$zone" =~ ^[a-z0-9_]+$ ]]; then
    printf '::error::zone %s: %s is not a name matching [a-z0-9_]+\n' "$zone" "$lock"
    return 1
  fi
  named="$(jq -r '(.zone | strings) // ""' "$lock")" || named=""
  want_content="$(jq -r '(.content_sha256 | strings) // ""' "$lock")" || want_content=""
  want_core="$(jq -r '(.core_image | strings) // ""' "$lock")" || want_core=""
  if [ "$named" != "$zone" ] || ! [[ "$want_content" =~ ^[0-9a-f]{64}$ ]] || [ -z "$want_core" ]; then
    printf '::error::zone %s: %s is not one lock object naming this zone with a 64-digit content_sha256 and a core_image\n' "$zone" "$lock"
    return 1
  fi
  core_id="$(image_config_digest "$CORE_IMAGE")" || return 1
  if [ "$want_core" != "$core_id" ]; then
    printf '::error::zone %s: its lock was built on core image %s, and the pinned %s is %s on this daemon; build and lock the zone against the pin\n' \
      "$zone" "$want_core" "$CORE_IMAGE" "$core_id"
    return 1
  fi
  if ! docker volume inspect "$vol" >/dev/null 2>&1; then
    printf '::error::zone %s: build volume %s is not on this daemon; run designer level build %s\n' "$zone" "$vol" "$zone"
    return 1
  fi
  if ! docker run --rm -m 1g --cpus 1 --network none -v "$vol:/src:ro" --entrypoint tar "$CORE_IMAGE" -C /src -cf - . \
    | tar -xf - -C "$dest" --no-same-owner; then
    printf '::error::zone %s: copying build volume %s failed\n' "$zone" "$vol"
    return 1
  fi
  if ! chmod -R u+rwX "$dest"; then
    printf '::error::zone %s: the copy of %s cannot be made readable\n' "$zone" "$vol"
    return 1
  fi
  if ! odd="$(find "$dest" ! -type f ! -type d -print -quit)"; then
    printf '::error::zone %s: the copy of %s cannot be listed\n' "$zone" "$vol"
    return 1
  fi
  if [ -n "$odd" ]; then
    printf '::error::zone %s: %s in %s is neither a regular file nor a directory\n' "$zone" "${odd#"$dest"/}" "$vol"
    return 1
  fi
  content="$(manifest_digest "$dest/level-manifest.json" content_sha256 2>/dev/null)" || content=""
  tree="$(manifest_digest "$dest/level-manifest.json" tree_sha256 2>/dev/null)" || tree=""
  if [ -z "$content" ] || [ -z "$tree" ]; then
    printf '::error::zone %s: %s holds no level-manifest.json with one tree_sha256 and one content_sha256\n' "$zone" "$vol"
    return 1
  fi
  if [ "$content" != "$want_content" ]; then
    printf '::error::zone %s: the manifest in %s holds content_sha256 %s and the lock holds %s\n' "$zone" "$vol" "$content" "$want_content"
    return 1
  fi
  if ! got="$(tree_sha256 "$dest")"; then
    printf '::error::zone %s: the file tree of %s cannot be hashed\n' "$zone" "$vol"
    return 1
  fi
  if [ "$got" != "$tree" ]; then
    printf '::error::zone %s: the file tree of %s does not hash to the %s its manifest names\n' "$zone" "$vol" "$tree"
    return 1
  fi
  printf '%s:%s' "$content" "$tree"
}

# $1 the locks directory. Names each *.lock.json in it that the checkout's HEAD
# does not hold, one ::error:: per lock, and returns 1 for any. A lock is taken
# by glob, so an untracked one would otherwise ride under an infra-commit label
# that does not contain it.
tracked_locks() {
  local dir="$1" root="$SCRIPT_DIR/.." tracked lock rel bad=0
  if ! tracked="$(git -C "$root" -c core.quotePath=false ls-tree -r --name-only HEAD -- designer/levels)"; then
    printf '::error::git cannot list designer/levels at HEAD, so no lock can be shown tracked\n'
    return 1
  fi
  for lock in "$dir"/*.lock.json; do
    [ -e "$lock" ] || break
    rel="designer/levels/${lock##*/}"
    if ! grep -qxF -- "$rel" <<<"$tracked"; then
      printf '::error::%s is not tracked at the riftal-infra commit; commit it or remove it before building\n' "$rel"
      bad=1
    fi
  done
  return "$bad"
}

# $1 the build context. Lays out etc/ and boot/ in it: the world index, the pit
# files, every zone with a lock, the boot scripts and the digest list of the
# index and of each zone's manifest. Sets INDEX_SHA and LEVELS_LABEL to what the
# labels hold.
# The locks are those of designer/levels, each tracked at HEAD, unless
# LEVEL_LOCKS_DIR names another directory, which is not checked against git.
# The caller tests this function's status, which turns errexit off inside it,
# so every command checks its own.
bake_levels() {
  local ctx="$1" locks="${LEVEL_LOCKS_DIR:-$SCRIPT_DIR/../designer/levels}"
  local prefix="${LEVEL_VOLUME_PREFIX:-riftal_smoke_level_}" index="$SCRIPT_DIR/../designer/world_index.json"
  local lock zone pair list name digest pit="$SCRIPT_DIR/../designer/pit"
  INDEX_SHA="" LEVELS_LABEL=""

  if ! command -v jq >/dev/null 2>&1; then
    printf '::error::jq is not installed, so no zone lock can be read\n'
    return 1
  fi
  if [ ! -s "$index" ]; then
    printf '::error::%s is missing or empty; the image carries it at /etc/riftal/world_index.json\n' "$index"
    return 1
  fi
  if [ ! -d "$locks" ]; then
    printf '::error::%s is not a directory, so no zone lock can be read\n' "$locks"
    return 1
  fi

  if [ -z "${LEVEL_LOCKS_DIR:-}" ]; then
    tracked_locks "$locks" || return 1
  fi

  mkdir -p "$ctx/etc/levels" "$ctx/boot" || return 1
  cp "$index" "$ctx/etc/world_index.json" || return 1
  INDEX_SHA="$(sha256sum "$ctx/etc/world_index.json" | cut -d' ' -f1)" || return 1
  mkdir -p "$ctx/etc/pit/mine_sets" || return 1
  cp "$pit/pit.sha256" "$pit/pit_index.json" "$ctx/etc/pit/" || return 1
  cp "$pit"/mine_sets/*.bin "$ctx/etc/pit/mine_sets/" || return 1
  if ! (cd "$ctx/etc/pit" && sha256sum --check --quiet pit.sha256); then
    printf '::error::%s differs from its pit.sha256, which every boot checks\n' "$pit"
    return 1
  fi
  list="$INDEX_SHA  /etc/riftal/world_index.json"$'\n'
  for lock in "$locks"/*.lock.json; do
    [ -e "$lock" ] || break
    zone="${lock##*/}"
    zone="${zone%.lock.json}"
    mkdir "$ctx/etc/levels/$zone" || return 1
    pair="$(bake_level "$zone" "$locks" "$prefix" "$ctx/etc/levels/$zone")" || {
      printf '%s\n' "$pair"
      return 1
    }
    LEVELS_LABEL+="${LEVELS_LABEL:+,}$zone=$pair"
    digest="$(sha256sum "$ctx/etc/levels/$zone/level-manifest.json" | cut -d' ' -f1)" || return 1
    list+="$digest  /etc/riftal/levels/$zone/level-manifest.json"$'\n'
  done
  if [ -z "$LEVELS_LABEL" ]; then
    printf '::error::%s holds no <zone>.lock.json, and the image would carry no level\n' "$locks"
    return 1
  fi

  for name in "${BOOT_SCRIPTS[@]}"; do
    cp "$SCRIPT_DIR/../images/plugins/$name" "$ctx/boot/${name##*/}" || return 1
    case "$name" in
      *.sh) chmod 0555 "$ctx/boot/${name##*/}" ;;
      *) chmod 0444 "$ctx/boot/${name##*/}" ;;
    esac || return 1
  done
  printf '%s' "$list" >"$ctx/boot/etc-riftal.sha256" || return 1
  chmod 0444 "$ctx/boot/etc-riftal.sha256" || return 1
  find "$ctx/etc" -type d -exec chmod 0755 {} + || return 1
  find "$ctx/etc" -type f -exec chmod 0444 {} + || return 1
}

# $1 the worker's directory in the build context, $2 an empty scratch
# directory. Installs vendor/ into $1 from composer.lock, without development
# packages, plugins or scripts, in a throwaway container of the pinned core
# image that holds only the worker's files and a verified composer.phar. The
# container prints vendor/ as a tar on stdout, and composer's own output goes to
# stderr.
install_worker_vendor() {
  local dir="$1" tmp="$2"
  if ! curl -fsSL --connect-timeout 20 --max-time 120 --retry 3 --retry-delay 2 -o "$tmp/composer.phar" \
    "https://getcomposer.org/download/$COMPOSER_VERSION/composer.phar"; then
    printf '::error::composer %s cannot be downloaded\n' "$COMPOSER_VERSION"
    return 1
  fi
  if ! printf '%s  %s\n' "$COMPOSER_SHA256" "$tmp/composer.phar" | sha256sum -c --quiet -; then
    printf '::error::the composer.phar downloaded for %s is not the pinned file\n' "$COMPOSER_VERSION"
    return 1
  fi
  mkdir "$tmp/in" || return 1
  cp -R "$dir/." "$tmp/in/" || return 1
  cp "$tmp/composer.phar" "$tmp/in/composer.phar" || return 1
  if ! tar -C "$tmp/in" -cf - . | docker run --rm -i -m 1g --cpus 2 --entrypoint sh "$CORE_IMAGE" -c "$COMPOSER_RETRY"'
    set -e
    mkdir /tmp/w
    tar -xf - -C /tmp/w
    cd /tmp/w
    export HOME=/tmp
    php composer.phar validate --strict --no-interaction >&2
    retry php composer.phar install --no-dev --no-interaction --no-progress --no-plugins --no-scripts --classmap-authoritative >&2
    find vendor -type d \( -iname test -o -iname tests -o -iname spec -o -iname "*.Tests" \) -prune -exec rm -r {} +
    find vendor -type f \( -name "*Test.php" -o -name "phpunit*" \) -delete
    tar -cf - vendor
  ' | tar -xf - -C "$dir" --no-same-owner; then
    printf '::error::composer could not install the feedback worker'"'"'s vendor/ from its composer.lock\n'
    return 1
  fi
}

# $1 the build context. Lays out feedback-worker/ in it, files 0444 and
# directories 0755: the tracked files of images/feedback-worker but tests/ and
# selftest.sh, and the vendor/ install_worker_vendor makes. Sets WORKER_SHA to
# the tree hash org.riftal.feedback-worker holds. A tracked file is read from
# the index, so an untracked one never rides under the infra-commit label.
# Every command checks its own status, so the function fails the same way
# whether or not the caller tests it.
bake_feedback_worker() {
  local ctx="$1" root="$SCRIPT_DIR/.." src=images/feedback-worker dir tracked rel need odd status tmp
  dir="$ctx/feedback-worker"
  WORKER_SHA=""
  if ! tracked="$(git -C "$root" -c core.quotePath=false ls-files -- "$src")"; then
    printf '::error::git cannot list %s, so the feedback worker cannot be laid out\n' "$src"
    return 1
  fi
  for need in composer.json composer.lock worker.php; do
    if ! grep -qxF -- "$src/$need" <<<"$tracked"; then
      printf '::error::%s/%s is not tracked at the riftal-infra commit; the release image carries it\n' "$src" "$need"
      return 1
    fi
  done
  mkdir -p "$dir" || return 1
  while IFS= read -r rel; do
    case "$rel" in "$src"/tests/* | "$src"/selftest.sh) continue ;; esac
    mkdir -p "$dir/$(dirname "${rel#"$src"/}")" || return 1
    cp -P "$root/$rel" "$dir/${rel#"$src"/}" || return 1
  done <<<"$tracked"
  if ! odd="$(find "$dir" ! -type f ! -type d -print -quit)"; then
    printf '::error::%s cannot be listed\n' "$dir"
    return 1
  fi
  if [ -n "$odd" ]; then
    printf '::error::%s is neither a regular file nor a directory\n' "${odd#"$dir"/}"
    return 1
  fi
  tmp="$(mktemp -d)" || return 1
  install_worker_vendor "$dir" "$tmp"
  status=$?
  rm -rf "$tmp"
  [ "$status" -eq 0 ] || return 1
  if ! odd="$(find "$dir" ! -type f ! -type d -print -quit)"; then
    printf '::error::%s cannot be listed\n' "$dir"
    return 1
  fi
  if [ -n "$odd" ]; then
    printf '::error::vendor/ holds %s, which is neither a regular file nor a directory\n' "${odd#"$dir"/}"
    return 1
  fi
  find "$dir" -type d -exec chmod 0755 {} + || return 1
  find "$dir" -type f -exec chmod 0444 {} + || return 1
  WORKER_SHA="$(tree_sha256 "$dir")" || return 1
}

# The modification time every file and directory in a layer carries.
LAYER_TIME='2000-01-01 00:00:00 UTC'

# $1 the stage, $2 the tar to write, then paths in the stage. Writes the paths
# and every directory above them, in name order, with root as owner, 0755 on
# each directory and LAYER_TIME on everything. A directory above a path is in
# the tar so that unpacking it never creates one with the time of the build.
# The same files make the same tar, so the layer ADD makes of it has the same
# digest from one release to the next.
pack_layer() {
  local stage="$1" out="$2" path part dir
  shift 2
  for path in "$@"; do
    dir=""
    for part in $(tr '/' ' ' <<<"${path%/*}"); do
      dir+="${dir:+/}$part"
      [ -d "$stage/$dir" ] || mkdir "$stage/$dir" || return 1
    done
  done
  find "$stage" -type d -exec chmod 0755 {} + || return 1
  {
    for path in "$@"; do
      dir=""
      for part in $(tr '/' ' ' <<<"${path%/*}"); do
        dir+="${dir:+/}$part"
        printf '%s\0' "$dir"
      done
      (cd "$stage" && find "$path" -print0)
    done
  } | LC_ALL=C sort -zu | tar -C "$stage" --null --no-recursion -T - -cf "$out" \
    --mtime="$LAYER_TIME" --owner=0 --group=0 --numeric-owner --format=gnu
}

# $1 the build context, $2 an empty scratch directory. Moves what the baking
# steps laid out in the context into the tars images/release/Dockerfile adds,
# one per layer, the least changing first: the levels, the resource packs, the
# feedback worker, the plugins, the scripts the image starts and the plugin
# configs.
pack_layers() {
  local ctx="$1" stage="$2"
  mkdir -p "$stage/etc" "$stage/opt/riftal" || return 1
  mv "$ctx/etc" "$stage/etc/riftal" || return 1
  mv "$ctx/resource_packs" "$ctx/feedback-worker" "$ctx/plugins" "$ctx/boot" "$ctx/plugin_data" "$ctx/start-release.sh" "$stage/opt/riftal/" || return 1
  pack_layer "$stage" "$ctx/levels.tar" etc/riftal || return 1
  pack_layer "$stage" "$ctx/resource-packs.tar" opt/riftal/resource_packs || return 1
  pack_layer "$stage" "$ctx/feedback-worker.tar" opt/riftal/feedback-worker || return 1
  pack_layer "$stage" "$ctx/plugins.tar" opt/riftal/plugins || return 1
  pack_layer "$stage" "$ctx/scripts.tar" opt/riftal/boot opt/riftal/start-release.sh || return 1
  pack_layer "$stage" "$ctx/plugin-data.tar" opt/riftal/plugin_data || return 1
}

# $1 an item, then a list. Succeeds when the item is in the list.
in_list() {
  local item="$1" entry
  shift
  for entry in "$@"; do
    [ "$entry" = "$item" ] && return 0
  done
  return 1
}

# $1 a checkout root. Prints an ::error:: for each top-level .sh of deploy/,
# migrations/ and images/ that is on neither list or on both, and for each
# HOST_SCRIPTS entry the checkout lacks. Returns 1 when it printed any.
classify_scripts() {
  local root="$1" path rel bad=0
  for path in "$root"/deploy/*.sh "$root"/migrations/*.sh "$root"/images/*.sh; do
    rel="${path#"$root"/}"
    if in_list "$rel" "${HOST_SCRIPTS[@]}" && in_list "$rel" "${NOT_CARRIED_SCRIPTS[@]}"; then
      printf '::error::%s is on both the host list and the not-carried list in release-image.sh\n' "$rel"
      bad=1
    elif ! in_list "$rel" "${HOST_SCRIPTS[@]}" && ! in_list "$rel" "${NOT_CARRIED_SCRIPTS[@]}"; then
      printf '::error::%s is on neither the host list nor the not-carried list in release-image.sh; put it on one\n' "$rel"
      bad=1
    fi
  done
  for rel in "${HOST_SCRIPTS[@]}"; do
    if [ ! -f "$root/$rel" ]; then
      printf '::error::%s is on the host list and is not in the checkout\n' "$rel"
      bad=1
    fi
  done
  return "$bad"
}

# $1 the ops image's build context, $2 MIGRATIONS_DIR, $3 GRANTS_SQL. Lays out
# ops/, sql/ and ops.sha256 in it, files 0444, scripts 0555 and directories
# 0755, and sets MIGRATIONS_SHA, GRANTS_SHA and OPS_SHA to what the labels
# hold. GRANTS_SHA is the hash of the copy in the context, so both images carry
# the one value and the ops image's label describes its own bytes. The locks
# are those of the levels bake_levels baked. The runbooks are the tracked
# deploy/*.md, so an untracked file never rides under a commit that lacks it.
# Every command checks its own status, so the function fails the same way
# whether or not the caller tests it.
bake_ops() {
  local ctx="$1" migrations="$2" grants="$3" root="$SCRIPT_DIR/.." src rel tracked doc docs=()
  local locks="${LEVEL_LOCKS_DIR:-$SCRIPT_DIR/../designer/levels}"
  tracked="$(git -C "$root" -c core.quotePath=false ls-files -- 'deploy/*.md')" || return 1
  while IFS= read -r doc; do
    case "$doc" in deploy/*/*) ;; deploy/*.md) docs+=("$doc") ;; esac
  done <<<"$tracked"
  mkdir -p "$ctx/ops/designer/levels" "$ctx/sql/migrations" || return 1
  for src in "${HOST_SCRIPTS[@]/#/$root/}" "$root/deploy/write-latency-probe.php" "${docs[@]/#/$root/}" \
    "$root/migrations/README.md" "$root/images/README.md"; do
    rel="${src#"$root"/}"
    mkdir -p "$ctx/ops/${rel%/*}" || return 1
    cp "$src" "$ctx/ops/$rel" || return 1
  done
  cp "$locks"/*.lock.json "$ctx/ops/designer/levels/" || return 1
  cp "$migrations"/*.sql "$ctx/sql/migrations/" || return 1
  cp "$grants" "$ctx/sql/grants.sql" || return 1
  GRANTS_SHA="$(sha256sum "$ctx/sql/grants.sql" | cut -d' ' -f1)" || return 1
  find "$ctx" -type d -exec chmod 0755 {} + || return 1
  find "$ctx" -type f -exec chmod 0444 {} + || return 1
  find "$ctx/ops" -type f -name '*.sh' -exec chmod 0555 {} + || return 1
  MIGRATIONS_SHA="$(tree_sha256 "$ctx/sql/migrations")" || return 1
  (cd "$ctx" && find ops sql -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum -- >ops.sha256) || return 1
  chmod 0444 "$ctx/ops.sha256" || return 1
  OPS_SHA="$(sha256sum "$ctx/ops.sha256" | cut -d' ' -f1)" || return 1
}

# $1 the ops image's ref, $2 the ref its base is built under, $3 an empty build
# context, $4 MIGRATIONS_DIR, $5 GRANTS_SQL, $6 the riftal-infra commit, $7 the
# riftal-game commit. Builds the base from images/backup and the ops image on
# it, and sets BID to the ops image's id and GRANTS_SHA as bake_ops does. Leaves
# neither the base nor, on a failure, the ops image on the daemon. Every command
# checks its own status, so the function fails the same way whether or not the
# caller tests it.
build_ops_image() {
  local bref="$1" base="$2" bctx="$3" migrations="$4" grants="$5" infra="$6" commit="$7"
  bake_ops "$bctx" "$migrations" "$grants" || return 1
  cp "$SCRIPT_DIR/../images/release/Dockerfile.backup" "$bctx/Dockerfile" || return 1
  docker build -t "$base" "$SCRIPT_DIR/../images/backup" || return 1
  if ! docker build \
    --build-arg "BACKUP_BASE_REPO=${base%:*}" \
    --build-arg "BACKUP_BASE_TAG=${base##*:}" \
    --label "org.riftal.infra-commit=$infra" \
    --label "org.riftal.game-commit=$commit" \
    --label "org.riftal.grants-sha256=$GRANTS_SHA" \
    --label "org.riftal.migrations-sha256=$MIGRATIONS_SHA" \
    --label "org.riftal.ops-sha256=$OPS_SHA" \
    -t "$bref" "$bctx"; then
    docker image rm "$base" >/dev/null 2>&1
    return 1
  fi
  if ! docker image rm "$base" >/dev/null || ! BID="$(docker image inspect --format '{{.Id}}' "$bref")"; then
    docker image rm "$bref" >/dev/null 2>&1
    return 1
  fi
}

main() {
  local phars="${1:?usage: release-image.sh <directory holding the built phars>}"
  local image="${RELEASE_IMAGE:-riftal/pocketmine-mp}"
  local backup_image="${BACKUP_IMAGE:-riftal/backup}"
  local date="${RELEASE_DATE:-$(date -u +%F)}"
  local name tag ref bref ctx bctx stage sums="" scripts="" packs="" id bid
  local commit="${GAME_COMMIT:-}" grants="${GRANTS_SQL:-}" migrations="${MIGRATIONS_DIR:-}" infra

  for name in "${REQUIRED_PHARS[@]}"; do
    if [ ! -s "$phars/$name" ]; then
      printf '::error::%s is missing or empty in %s; the release image carries it\n' "$name" "$phars"
      return 1
    fi
  done
  if [ ! -s "$SCRIPT_DIR/../images/plugins/$CAPTURE_SCRIPT" ]; then
    printf '::error::%s is missing or empty in %s; the release image carries it\n' "$CAPTURE_SCRIPT" "$SCRIPT_DIR/../images/plugins"
    return 1
  fi

  if ! [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::GAME_COMMIT "%s" is not a full 40-character riftal-game sha\n' "$commit"
    return 1
  fi
  if [ ! -f "$grants" ] || [ ! -s "$grants" ]; then
    printf '::error::GRANTS_SQL "%s" is not a non-empty regular file; the image records its sha256\n' "$grants"
    return 1
  fi
  if [ ! -d "$migrations" ] || ! compgen -G "$migrations/*.sql" >/dev/null; then
    printf '::error::MIGRATIONS_DIR "%s" is not a directory holding a .sql file; the ops image carries them\n' "$migrations"
    return 1
  fi

  infra="$(infra_commit "$SCRIPT_DIR/.." 2>&1)" || {
    printf '::error::%s\n' "$infra"
    return 1
  }
  classify_scripts "$SCRIPT_DIR/.." || return 1

  core_image || return 1
  tag="$(release_tag "$date" "${CORE_IMAGE#*:}" "$commit" "$infra")" || return 1
  ref="$image:$tag"
  bref="$backup_image:$tag"

  for name in "$ref" "$bref"; do
    if docker image inspect "$name" >/dev/null 2>&1; then
      printf '::error::%s already exists; a release tag is immutable and is never rebuilt\n' "$name"
      return 1
    fi
  done

  ctx="$(mktemp -d)"
  bctx="$(mktemp -d)"
  stage="$(mktemp -d)"
  trap 'chmod -R u+rwX "$ctx" "$bctx" "$stage" 2>/dev/null; rm -rf "$ctx" "$bctx" "$stage"' RETURN
  mkdir "$ctx/plugins"
  cp "$SCRIPT_DIR/../images/release/Dockerfile" "$ctx/Dockerfile"
  for name in "${REQUIRED_PHARS[@]}"; do
    cp "$phars/$name" "$ctx/plugins/$name"
    chmod 0444 "$ctx/plugins/$name"
    sums+="${sums:+,}$name=$(sha256sum "$ctx/plugins/$name" | cut -d' ' -f1)"
  done
  cp "$SCRIPT_DIR/../images/plugins/$CAPTURE_SCRIPT" "$ctx/plugins/$CAPTURE_SCRIPT"
  chmod 0444 "$ctx/plugins/$CAPTURE_SCRIPT"
  sums+=",$CAPTURE_SCRIPT=$(sha256sum "$ctx/plugins/$CAPTURE_SCRIPT" | cut -d' ' -f1)"

  for name in "${SHIPPED_PLUGINS[@]}"; do
    cp "$SCRIPT_DIR/../images/plugins/$name" "$ctx/plugins/$name"
    chmod 0444 "$ctx/plugins/$name"
    scripts+="${scripts:+,}$name=$(sha256sum "$ctx/plugins/$name" | cut -d' ' -f1)"
  done

  cp "$SCRIPT_DIR/../images/release/start-release.sh" "$ctx/start-release.sh"
  chmod 0555 "$ctx/start-release.sh"
  cp -R "$SCRIPT_DIR/../images/plugins/resource_packs" "$ctx/resource_packs"
  chmod 0444 "$ctx/resource_packs"/*
  for name in "$ctx/resource_packs"/*.mcpack; do
    packs+="${packs:+,}${name##*/}=$(sha256sum "$name" | cut -d' ' -f1)"
  done
  for name in RiftalAccounts RiftalEffects RiftalItems RiftalMines RiftalRanks RiftalCells RiftalEconomy RiftalGangs RiftalRiots RiftalPlots RiftalRares RiftalWelcome RiftalFeedback; do
    mkdir -p "$ctx/plugin_data/$name"
    bake_config "$(plugin_config "$name")" "$ctx/plugin_data/$name/config.yml" || return 1
    if [ "$name" = RiftalFeedback ]; then
      # The plugin reports the build it runs in each record it stores.
      if ! sed -i "s/^build: .*/build: \"$tag\"/" "$ctx/plugin_data/$name/config.yml" \
        || [ "$(grep -c "^build: \"$tag\"\$" "$ctx/plugin_data/$name/config.yml")" != 1 ]; then
        printf '::error::%s holds no single "build:" line to set to the release tag\n' "$(plugin_config "$name")"
        return 1
      fi
    fi
    chmod 0444 "$ctx/plugin_data/$name/config.yml"
  done

  bake_levels "$ctx" || return 1
  bake_feedback_worker "$ctx" || return 1
  pack_layers "$ctx" "$stage" || return 1
  build_ops_image "$bref" "$backup_image-base:$tag" "$bctx" "$migrations" "$grants" "$infra" "$commit" || return 1
  bid="$BID"

  docker build \
    --build-arg "CORE_REPO=${CORE_IMAGE%:*}" \
    --build-arg "CORE_TAG=${CORE_IMAGE##*:}" \
    --label "org.riftal.core-image=$CORE_IMAGE" \
    --label "org.riftal.phars=$sums" \
    --label "org.riftal.script-plugins=$scripts" \
    --label "org.riftal.resource-packs=$packs" \
    --label "org.riftal.game-commit=$commit" \
    --label "org.riftal.infra-commit=$infra" \
    --label "org.riftal.grants-sha256=$GRANTS_SHA" \
    --label "org.riftal.world-index-sha256=$INDEX_SHA" \
    --label "org.riftal.levels=$LEVELS_LABEL" \
    --label "org.riftal.feedback-worker=$WORKER_SHA" \
    --label "org.riftal.backup-image=$bid" \
    -t "$ref" "$ctx" || {
    docker image rm "$bref" >/dev/null 2>&1
    return 1
  }

  id="$(docker image inspect --format '{{.Id}}' "$ref")" || return 1
  printf 'ops image %s (%s)\n' "$bref" "$bid"
  printf 'release image %s (%s) built from %s\n' "$ref" "$id" "$CORE_IMAGE"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi

#!/usr/bin/env bash
# Self-test for release-image.sh (riftal-infra#1251, #1422): the tag follows
# spec 016's naming, <date>-core<7>-game<7>-infra<7>, and changes with the
# riftal-game commit and the riftal-infra commit. Malformed tag input, each
# phar when empty, a GAME_COMMIT that is not a full lowercase sha, a GRANTS_SQL
# that is not a non-empty regular file, a checkout that is not the top of a git
# work tree of its own, whose status git cannot report or that has a tracked
# change, and an existing tag are refused. Every case runs a copy of the
# release files committed in a temporary repository, started from another
# repository's directory, so the commit it names is the one read from beside
# the script. The image records GAME_COMMIT, the riftal-infra commit and the
# sha256 of GRANTS_SQL in its labels and holds no grants.sql. The image it
# builds is on ubuntu:24.04 and the pinned core revision, holds the phars named
# in REQUIRED_PHARS intact in /opt/riftal/plugins, owned by root, mode 0444 and
# in a root-owned 0755 directory pocketmine cannot write, holds none in
# /plugins, has pocketmine as its configured user and is never tagged latest.
# Each file of SHIPPED_PLUGINS is held in /opt/riftal/plugins likewise, and so
# is RiftalCapture.php, whose sha256 is in org.riftal.phars; a checkout where it
# is missing or empty is refused. The image's healthcheck is the RakNet ping in
# /opt/riftal/boot with the dev stack's timings. The
# committed resource packs, their yml and the staging script are held in
# /opt/riftal/resource_packs read-only, and each pack's sha256 is in a label.
# The thirteen configs in /opt/riftal/plugin_data equal their sources but for
# whole-line comments, the database host and schema, which are blank, and
# RiftalFeedback's build line, which is the release tag, and
# none holds a comment line, riftal_dev or "mysql". bake_config keeps a # inside
# a quoted value, and refuses, writing nothing, a host or schema line that is
# missing or repeated, a riftal_dev left over and a password other than "",
# which fails a release build before any image. The phars given are stubs with a
# real plugin.yml. A DesignBridge.phar, a RiftalDevBots.php or a RiftalDevKit.php
# added to the allowlists, a phar under a release name that declares the name DesignBridge and
# a file that is no phar are each refused before a build. The plugin check of
# riftal-deploy.sh reads the built image as clean, and names a DesignBridge.phar
# in an image built on it.
# The levels are fixtures: two zones in volumes of the self-test's own
# riftal_smoke_ prefix, locked against the pinned core image, never the dev
# stack's build volumes or the committed locks. A volume that is missing, a
# manifest whose content_sha256 is not the lock's, a tree that is not its
# manifest's and a lock built on another core image are each refused naming the
# zone, and so is a locks directory with no lock, all before a build. A boot
# script that cannot be copied fails the build with no image left. In a checkout
# whose designer/levels holds committed locks, read with LEVEL_LOCKS_DIR unset,
# a lock that is not tracked is refused by name and the tracked ones are baked.
# In the
# image, the world index, the pit files and the seven boot files equal the
# checkout's, a pit file that differs from pit.sha256 is refused before a build,
# /etc/riftal/levels holds the locked zones and no other, each hashing to its
# manifest, the digest list checks and the labels record them, and pocketmine
# can write nothing under /etc/riftal or /opt/riftal/boot.
# The ops image built beside it (ADR 045 item 1) is inspected only by running
# explicit harmless commands in it, never its own command, which is the backup
# loop. Its ops.sha256 lists the checkout's host files, the zone locks, the
# MIGRATIONS_DIR files and GRANTS_SQL byte for byte and verifies in it, nothing
# else is under /opt/riftal, root owns it all with files 0444, scripts 0555 and
# directories 0755, its labels equal the release image's, both grants-sha256
# labels are the sha256 of the grants.sql inside it, and they record the
# migrations and ops.sha256, the release image's org.riftal.backup-image is its
# id, and its command is backup-loop.sh. Every top-level .sh of deploy/,
# migrations/ and images/ is on exactly one of the two lists, a fixture script on
# neither or on both fails the build naming it, as does a host script missing
# from the checkout, a MIGRATIONS_DIR with no .sql file and one holding a file
# that cannot be copied, and an existing ops image tag is refused. The ops image
# is on ubuntu 24.04, carries the runbooks git tracks and no untracked one, and
# HOST_SCRIPTS is ADR 045's list of 13, wipe-lib.sh, rare-census.sh, feedback-report.sh and riftal-deploy.sh.
# Builds on the local daemon under riftal_smoke_ names and removes them. Needs
# the core image pinned in images/core-image.sha.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/release-fixture.sh"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=142
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

boot_scripts=(deliver-world-index.sh deliver-pit-index.sh seed-levels.sh level-args.sh
  dev-plugins.sh restart/boot-gate.sh restart/raknet-ping.php)
resource_packs=(bbstudio_RP.mcpack riftal_effects_RP.mcpack riftal_items_RP.mcpack)

git_fixture() {
  git -c user.name=selftest -c user.email=selftest@example.invalid -c commit.gpgsign=false "$@"
}
# $1 the root to lay the release files out under, at their repository paths.
copy_release_files() {
  mkdir -p "$1/deploy" "$1/designer" "$1/images/release" "$1/images/plugins/instance-only" "$1/images/plugins/restart"
  cp "$DIR/release-image.sh" "$1/deploy/"
  cp "$DIR/../designer/world_index.json" "$1/designer/"
  cp -R "$DIR/../designer/pit" "$1/designer/"
  for name in "${boot_scripts[@]}"; do cp "$DIR/../images/plugins/$name" "$1/images/plugins/$name"; done
  cp "$DIR/../images/plugins/RiftalCapture.php" "$1/images/plugins/"
  cp "$DIR/../images/core-image.sh" "$DIR/../images/core-image.sha" "$1/images/"
  cp "$DIR/../images/release/Dockerfile" "$DIR/../images/release/Dockerfile.backup" "$DIR/../images/release/start-release.sh" "$1/images/release/"
  mkdir -p "$1/migrations" "$1/images/backup"
  cp "$DIR"/*.sh "$DIR"/*.md "$DIR/write-latency-probe.php" "$1/deploy/"
  cp "$DIR"/../migrations/*.sh "$DIR/../migrations/README.md" "$1/migrations/"
  cp "$DIR"/../images/*.sh "$DIR/../images/README.md" "$1/images/"
  cp "$DIR/../images/backup/Dockerfile" "$1/images/backup/"
  mkdir -p "$1/images/feedback-worker"
  cp -R "$DIR/../images/feedback-worker"/{composer.json,composer.lock,worker.php,selftest.sh,src,tests} "$1/images/feedback-worker/"
  cp "$DIR/../images/plugins/RiftalAccounts.config.yml" "$DIR/../images/plugins/RiftalDownstreamLimit.php" \
    "$DIR/../images/plugins/RiftalHeartbeat.php" "$DIR/../images/plugins/RiftalNetherNetTimeout.php" \
    "$DIR/../images/plugins/RiftalDifficulty.php" "$DIR/../images/plugins/RiftalPitTime.php" "$1/images/plugins/"
  cp -R "$DIR/../images/plugins/resource_packs" "$1/images/plugins/"
  cp "$DIR/../images/plugins/instance-only/RiftalMines.config.yml.template"     "$DIR/../images/plugins/instance-only/RiftalRanks.config.yml"     "$DIR/../images/plugins/instance-only/RiftalCells.config.yml"     "$DIR/../images/plugins/instance-only/RiftalEffects.config.yml"     "$DIR/../images/plugins/instance-only/RiftalItems.config.yml"     "$DIR/../images/plugins/instance-only/RiftalEconomy.config.yml"     "$DIR/../images/plugins/instance-only/RiftalGangs.config.yml"     "$DIR/../images/plugins/instance-only/RiftalPlots.config.yml"     "$DIR/../images/plugins/instance-only/RiftalRares.config.yml"     "$DIR/../images/plugins/instance-only/RiftalWelcome.config.yml" "$DIR/../images/plugins/instance-only/RiftalFeedback.config.yml"     "$1/images/plugins/instance-only/"
  cp -R "$DIR/../images/release/config" "$1/images/release/"
}
# $1 a new repository root holding one commit of the release files.
commit_checkout() {
  copy_release_files "$1"
  git init -q "$1"
  git_fixture -C "$1" add -A
  git_fixture -C "$1" commit -q -m fixture
}

sha="$(tr -d '[:space:]' < "$DIR/../images/core-image.sha")"
image="riftal_smoke_release/pocketmine-mp"
bimage="riftal_smoke_release/backup"
GAME_COMMIT=0123456789abcdef0123456789abcdef01234567
work="$(mktemp -d)"

# An Anthropic key, or a Discord webhook address with its token when it has one.
SECRET_RE='sk-ant-[A-Za-z0-9_-]{20,}|https://(discord|discordapp)\.com/api/webhooks/[0-9]+(/[A-Za-z0-9_-]+)?'

# Reads `grep -rEo` lines, "<file>:<match>", and prints the files that hold a
# match other than Webhook::TEST_ADDRESS, the one address the worker's tests use.
# A real address in a file that also holds the test address is still printed.
unlisted_secrets() {
  { grep -vxE '.*:https://discord\.com/api/webhooks/1234567890/canary-test-token' || true; } | cut -d: -f1 | sort -u
}
infra="$work/infra"
commit_checkout "$infra"
infra_sha="$(git -C "$infra" rev-parse HEAD)"
# Untracked, and not an input to the build, so no image may carry it.
printf 'untracked\n' > "$infra/deploy/untracked-runbook.md"
printf 'untracked\n' > "$infra/images/feedback-worker/untracked-note"
tag="2026-10-21-core${sha:0:7}-game${GAME_COMMIT:0:7}-infra${infra_sha:0:7}"
# A different repository with a commit of its own, as the working directory of
# every run, so a commit read from the working directory names the wrong one.
elsewhere="$work/elsewhere"
commit_checkout "$elsewhere"
printf 'marker\n' > "$elsewhere/marker"
git_fixture -C "$elsewhere" add marker
git_fixture -C "$elsewhere" commit -q -m marker
cd "$elsewhere"
. "$infra/deploy/release-image.sh"
level_prefix="riftal_smoke_rel_$$_level_"
tries="$(RETRY_STEP=0 sh -c "$COMPOSER_RETRY"'
  calls=0; flaky() { calls=$((calls + 1)); [ "$calls" -ge 3 ]; }
  retry flaky && echo "flaky ok after $calls"
  calls=0; down() { calls=$((calls + 1)); false; }
  retry down || echo "down ended after $calls"' 2>/dev/null)"
if [ "$tries" = $'flaky ok after 3\ndown ended after 5' ]; then
  pass "the composer install is tried again after a failed download and ends after five tries"
else
  fail "the retry gave: $tries"
fi
level_vols=()
# docker image ls takes one repository argument at most, so list all and filter.
remove_images() {
  docker image ls --format '{{.Repository}} {{.Tag}}' 2>/dev/null \
    | awk -v a="$image" -v b="$bimage" -v c="$bimage-base" '($1 == a || $1 == b || $1 == c) { print $1 ":" $2 }' \
    | xargs -r docker image rm >/dev/null 2>&1 || true
}
cleanup() {
  remove_images
  docker volume rm "${level_vols[@]}" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
# A persistent daemon may hold images an earlier run left behind.
remove_images

# $1 the case, $2 the message the refusal must carry, $3 a sed program that
# breaks a copy of the Accounts config. A refused config is not written.
refuses_config() {
  local out
  sed -e "$3" "$DIR/../images/plugins/RiftalAccounts.config.yml" >"$work/broken.yml"
  rm -f "$work/baked.yml"
  if out="$(bake_config "$work/broken.yml" "$work/baked.yml" 2>&1)"; then
    fail "$1 was accepted"
  elif grep -qF -- "$2" <<<"$out" && [ ! -e "$work/baked.yml" ]; then
    pass "$1 is refused, and nothing is written"
  else
    fail "$1 was refused without saying '$2', or was written: $out"
  fi
}
refuses_config "a config with no host line" 'holds 0 "  host: " lines' '/^  host: /d'
refuses_config "a config with two host lines" 'holds 2 "  host: " lines' '/^  host: /p'
refuses_config "a config with no schema line" 'holds 0 "  schema: " lines' '/^  schema: /d'
refuses_config "a config with two schema lines" 'holds 2 "  schema: " lines' '/^  schema: /p'
refuses_config "a config naming riftal_dev outside its schema line" "names riftal_dev" 's/^  username: .*/  username: "riftal_dev"/'
refuses_config "a config with a password" "holds a password other than" 's/^  password: .*/  password: "x"/'
refuses_config "a config with a password in a flow mapping" "holds a password other than" 's/^  password: .*/  extra: {password: "x"}/'

sed -e 's/^  username: .*/  username: "a # b"\n    # indented/' "$DIR/../images/plugins/RiftalAccounts.config.yml" >"$work/hash.yml"
if bake_config "$work/hash.yml" "$work/hash.baked.yml" && grep -qxF '  username: "a # b"' "$work/hash.baked.yml" \
  && ! grep -q '^[[:space:]]*#' "$work/hash.baked.yml"; then
  pass "a # inside a quoted value survives while every whole-line comment goes"
else
  fail "the baked config is: $(cat "$work/hash.baked.yml" 2>/dev/null)"
fi

core_image
core_id="$(image_config_digest "$CORE_IMAGE")"
content_a="$(printf 'a%.0s' {1..64})"
content_b="$(printf 'b%.0s' {1..64})"
locks="$work/locks"
mkdir "$locks"
# $1 zone, $2 the content_sha256 its manifest and lock record. Creates its
# build volume under the self-test's own prefix and locks it.
fixture_level() {
  level_vols+=("$level_prefix$1")
  docker volume create "$level_prefix$1" >/dev/null
  fixture_tree "$level_prefix$1" "$1"
  fixture_manifest "$level_prefix$1" "$2"
  fixture_lock "$locks" "$1" "$2" "$core_id"
}
fixture_level smoke_a "$content_a"
fixture_level smoke_b "$content_b"
export LEVEL_LOCKS_DIR="$locks" LEVEL_VOLUME_PREFIX="$level_prefix"

if [ "$(release_tag 2026-10-21 "$sha" "$GAME_COMMIT" "$infra_sha")" = "$tag" ]; then
  pass "the tag is $tag"
else
  fail "the tag was not $tag"
fi
if [[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ && "$tag" != latest ]]; then
  pass "the tag is one the deploy scripts accept"
else
  fail "$tag is not an accepted image tag"
fi
other_game=fedcba9876543210fedcba9876543210fedcba98
other_infra=89abcdef0123456789abcdef0123456789abcdef
if [ "$(release_tag 2026-10-21 "$sha" "$other_game" "$infra_sha")" != "$tag" ]; then
  pass "a different riftal-game commit gives a different tag"
else
  fail "a different riftal-game commit gave the same tag"
fi
if [ "$(release_tag 2026-10-21 "$sha" "$GAME_COMMIT" "$other_infra")" != "$tag" ]; then
  pass "a different riftal-infra commit gives a different tag"
else
  fail "a different riftal-infra commit gave the same tag"
fi
other_core=76543210fedcba9876543210fedcba9876543210
if [ "$(release_tag 2026-10-21 "$other_core" "$GAME_COMMIT" "$infra_sha")" != "$tag" ]; then
  pass "a different core pin gives a different tag"
else
  fail "a different core pin gave the same tag"
fi
for bad in "2026-10-2 $sha $GAME_COMMIT $infra_sha" "2026-10-21 ${sha:0:7} $GAME_COMMIT $infra_sha" \
  "2026-10-21 $sha ${GAME_COMMIT:0:7} $infra_sha" "2026-10-21 $sha $GAME_COMMIT latest" \
  "2026-10-21 $sha ${GAME_COMMIT^^} $infra_sha"; do
  # shellcheck disable=SC2086
  if release_tag $bad >/dev/null 2>&1; then
    fail "release_tag accepted: $bad"
  else
    pass "release_tag refuses: $bad"
  fi
done

phars="$work/phars"
mkdir "$phars"
export GAME_COMMIT
export GRANTS_SQL="$work/grants.sql"
migrations="$work/migrations"
mkdir "$migrations" "$work/nosql"
printf 'CREATE TABLE smoke_a (id INT);\n' > "$migrations/0001_a.sql"
printf 'CREATE TABLE smoke_b (id INT);\n' > "$migrations/0002_b.sql"
printf 'not a migration\n' > "$migrations/notes.txt"
cp "$migrations/notes.txt" "$work/nosql/"
export MIGRATIONS_DIR="$migrations"
# $1 the root of a checkout of the release files, whose script is run as a
# release runs it.
release_from() {
  RELEASE_IMAGE=$image BACKUP_IMAGE=$bimage RELEASE_DATE=2026-10-21 bash "$1/deploy/release-image.sh" "$phars"
}
printf 'REVOKE IF EXISTS riftal_role_accounts FROM riftal_role_mines;\n' > "$GRANTS_SQL"
built="$work/built"
mkdir -m 0777 "$built"
fixture_stub_php "$work/stub.php"
chmod 0644 "$work/stub.php"
docker run --rm -m 1g --cpus 1 --network none -v "$built:/out" -v "$work/stub.php:/stub.php:ro" --entrypoint php "$CORE_IMAGE" \
  -d phar.readonly=0 /stub.php /out 1.0.0
for name in "${REQUIRED_PHARS[@]}"; do cp "$built/$name" "$phars/$name"; done

for name in "${REQUIRED_PHARS[@]}"; do
  : > "$phars/$name"
  if out="$(release_from "$infra" 2>&1)"; then
    fail "an empty $name was accepted"
  elif grep -qF "$name is missing or empty" <<<"$out"; then
    pass "an empty $name is refused by name"
  else
    fail "an empty $name was refused without naming it: $out"
  fi
  cp "$built/$name" "$phars/$name"
done

for bad in "" 0123456789abcdef 0123456789ABCDEF0123456789ABCDEF01234567 "${GAME_COMMIT}0"; do
  if out="$(GAME_COMMIT=$bad release_from "$infra" 2>&1)"; then
    fail "GAME_COMMIT '$bad' was accepted"
  elif grep -qF "GAME_COMMIT \"$bad\" is not a full 40-character" <<<"$out"; then
    pass "GAME_COMMIT '$bad' is refused by value"
  else
    fail "GAME_COMMIT '$bad' was refused without naming it: $out"
  fi
done
: > "$work/empty.sql"
for bad in "" "$work/gone.sql" "$work/empty.sql" "$work"; do
  if out="$(GRANTS_SQL=$bad release_from "$infra" 2>&1)"; then
    fail "GRANTS_SQL '$bad' was accepted"
  elif grep -qF "GRANTS_SQL \"$bad\" is not a non-empty regular file" <<<"$out"; then
    pass "GRANTS_SQL '$bad' is refused by value"
  else
    fail "GRANTS_SQL '$bad' was refused without naming it: $out"
  fi
done
for bad in "" "$work/gone" "$work/nosql" "$GRANTS_SQL"; do
  if out="$(MIGRATIONS_DIR=$bad release_from "$infra" 2>&1)"; then
    fail "MIGRATIONS_DIR '$bad' was accepted"
  elif grep -qF "MIGRATIONS_DIR \"$bad\" is not a directory holding a .sql file" <<<"$out"; then
    pass "MIGRATIONS_DIR '$bad' is refused by value"
  else
    fail "MIGRATIONS_DIR '$bad' was refused without naming it: $out"
  fi
done
mkdir "$work/dangling"
cp "$migrations/0001_a.sql" "$migrations/0002_b.sql" "$work/dangling/"
ln -s "$work/gone.sql" "$work/dangling/0003_c.sql"
if out="$(MIGRATIONS_DIR=$work/dangling release_from "$infra" 2>&1)"; then
  fail "a migration that cannot be copied was accepted"
  docker image rm "$image:$tag" "$bimage:$tag" >/dev/null 2>&1 || true
elif grep -qF "0003_c.sql" <<<"$out" && [ -z "$(docker image ls -q "$image")$(docker image ls -q "$bimage")" ]; then
  pass "a migration that cannot be copied is refused by name, leaving no image"
else
  fail "a migration that cannot be copied was refused without naming it or left an image: $out"
fi

# $1 the checkout to run, $2 the message the refusal must carry, $3 the case.
refuses_infra() {
  local out
  if out="$(release_from "$1" 2>&1)"; then
    fail "$3 was accepted"
  elif grep -qF "$2" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
    pass "$3 is refused before a build"
  else
    fail "$3 was refused without saying why: $out"
  fi
}
copy_release_files "$work/plain"
refuses_infra "$work/plain" "is not a git checkout with a commit" "a checkout with no .git"
copy_release_files "$work/unborn"
git init -q "$work/unborn"
refuses_infra "$work/unborn" "is not a git checkout with a commit" "a checkout with no commit"
copy_release_files "$infra/.git"
refuses_infra "$infra/.git" "is not the top of its own git work tree" "release files inside a .git directory"
rm -rf "$infra/.git/deploy" "$infra/.git/images"
copy_release_files "$infra/sub"
refuses_infra "$infra/sub" "is not the top of its own git work tree" "release files in an untracked subdirectory of a repository"
rm -rf "$infra/sub"
commit_checkout "$work/badindex"
printf 'not an index\n' > "$work/badindex/.git/index"
refuses_infra "$work/badindex" "git status failed in" "a checkout whose status git cannot report"
printf '\n' >> "$infra/images/release/Dockerfile"
refuses_infra "$infra" "has tracked changes since $infra_sha" "a checkout with a modified tracked file"
git -C "$infra" checkout -q -- images/release/Dockerfile
printf 'new\n' > "$infra/added"
git -C "$infra" add added
refuses_infra "$infra" "has tracked changes since $infra_sha" "a checkout with a staged new file"
git -C "$infra" reset -q
commit_checkout "$work/nocapture"
git_fixture -C "$work/nocapture" rm -q images/plugins/RiftalCapture.php
git_fixture -C "$work/nocapture" commit -q -m nocapture
refuses_infra "$work/nocapture" "RiftalCapture.php is missing or empty" "a checkout without RiftalCapture.php"
commit_checkout "$work/emptycapture"
: > "$work/emptycapture/images/plugins/RiftalCapture.php"
git_fixture -C "$work/emptycapture" commit -q -a -m emptycapture
refuses_infra "$work/emptycapture" "RiftalCapture.php is missing or empty" "a checkout with an empty RiftalCapture.php"
commit_checkout "$work/badconfig"
sed -i 's/^  password: .*/  password: "x"/' "$work/badconfig/images/release/config/RiftalRiots.config.yml"
git_fixture -C "$work/badconfig" commit -q -a -m badconfig
refuses_infra "$work/badconfig" "RiftalRiots.config.yml holds a password other than" "a checkout whose Riots config holds a password"

# $1 the checkout to run, $2 the message the refusal must carry, $3 the case.
# The ops image is built first, so neither image may exist after a refusal.
refuses_plugin() {
  local out
  if out="$(release_from "$1" 2>&1)"; then
    fail "$3 was accepted"
    remove_images
  elif grep -qF -- "$2" <<<"$out" && [ -z "$(docker image ls -q "$image")$(docker image ls -q "$bimage")" ]; then
    pass "$3 is refused before a build"
  else
    fail "$3 was refused without saying why: $out"
  fi
}
commit_checkout "$work/devphar"
sed -i 's/^REQUIRED_PHARS=($/&DesignBridge.phar/' "$work/devphar/deploy/release-image.sh"
git_fixture -C "$work/devphar" commit -q -a -m devphar
fixture_named_phar "$work/designbridge" DesignBridge.phar DesignBridge
cp "$work/designbridge/DesignBridge.phar" "$phars/"
refuses_plugin "$work/devphar" "no dev plugin, and this one would hold DesignBridge.phar" "a DesignBridge.phar added to REQUIRED_PHARS"
rm "$phars/DesignBridge.phar"
commit_checkout "$work/devscript"
cp "$DIR/../images/plugins/RiftalDevBots.php" "$work/devscript/images/plugins/"
sed -i 's/^SHIPPED_PLUGINS=(/&RiftalDevBots.php /' "$work/devscript/deploy/release-image.sh"
git_fixture -C "$work/devscript" add -A
git_fixture -C "$work/devscript" commit -q -m devscript
refuses_plugin "$work/devscript" "no dev plugin, and this one would hold RiftalDevBots.php" "a RiftalDevBots.php added to SHIPPED_PLUGINS"
commit_checkout "$work/devkit"
printf '<?php\n/**\n * @name RiftalDevKit\n */\n' > "$work/devkit/images/plugins/RiftalDevKit.php"
sed -i 's/^SHIPPED_PLUGINS=(/&RiftalDevKit.php /' "$work/devkit/deploy/release-image.sh"
git_fixture -C "$work/devkit" add -A
git_fixture -C "$work/devkit" commit -q -m devkit
refuses_plugin "$work/devkit" "no dev plugin, and this one would hold RiftalDevKit.php" "a RiftalDevKit.php added to SHIPPED_PLUGINS"
cp "$work/designbridge/DesignBridge.phar" "$phars/RiftalLogo.phar"
refuses_plugin "$infra" "RiftalLogo.phar, which declares the name DesignBridge" "a RiftalLogo.phar that declares the name DesignBridge"
printf 'no phar\n' > "$phars/RiftalLogo.phar"
refuses_plugin "$infra" "RiftalLogo.phar: its plugin name cannot be read" "a RiftalLogo.phar that is no phar"
cp "$built/RiftalLogo.phar" "$phars/RiftalLogo.phar"

if out="$(classify_scripts "$infra")"; then
  pass "every top-level .sh of deploy, migrations and images is on exactly one list"
else
  fail "the lists do not sort every script: $out"
fi
adr_host="deploy/backup.sh deploy/backup-loop.sh deploy/restore.sh deploy/wipe.sh deploy/wipe-volumes.sh
  deploy/wipe-check.sh deploy/wipe-lib.sh deploy/binlog-check.sh deploy/custody-alert-check.sh
  deploy/grants-revoke-check.sh deploy/write-latency-probe.sh deploy/write-latency-check.sh
  migrations/run-migrations.sh images/loads-check.sh deploy/rare-census.sh deploy/feedback-report.sh deploy/riftal-deploy.sh deploy/riftal-watch.sh"
# shellcheck disable=SC2086
if [ "$(printf '%s\n' "${HOST_SCRIPTS[@]}" | LC_ALL=C sort)" = "$(printf '%s\n' $adr_host | LC_ALL=C sort)" ]; then
  pass "HOST_SCRIPTS is the 13 scripts ADR 045 item 1 lists, wipe-lib.sh, which two of them source, rare-census.sh, feedback-report.sh, riftal-deploy.sh and riftal-watch.sh"
else
  fail "HOST_SCRIPTS is not ADR 045's list: ${HOST_SCRIPTS[*]}"
fi
commit_checkout "$work/unclassified"
printf '#!/bin/sh\n' > "$work/unclassified/deploy/new-tool.sh"
git_fixture -C "$work/unclassified" add -A
git_fixture -C "$work/unclassified" commit -q -m unclassified
refuses_infra "$work/unclassified" "deploy/new-tool.sh is on neither" "a script on neither list"
commit_checkout "$work/nohost"
git_fixture -C "$work/nohost" rm -q deploy/restore.sh
git_fixture -C "$work/nohost" commit -q -m nohost
refuses_infra "$work/nohost" "deploy/restore.sh is on the host list and is not in the checkout" "a host script missing from the checkout"
if out="$(NOT_CARRIED_SCRIPTS+=(deploy/backup.sh); classify_scripts "$infra")"; then
  fail "a script on both lists was accepted"
elif grep -qF "deploy/backup.sh is on both" <<<"$out"; then
  pass "a script on both lists is refused by name"
else
  fail "a script on both lists was refused without naming it: $out"
fi

# $1 a locks directory, $2 the zone the refusal must name, $3 the message it
# must carry, $4 the case. A refused build leaves no image.
refuses_levels() {
  local out
  if out="$(LEVEL_LOCKS_DIR="$1" release_from "$infra" 2>&1)"; then
    fail "$4 was accepted"
  elif grep -qF "zone $2: " <<<"$out" && grep -qF -- "$3" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
    pass "$4 is refused naming zone $2, before a build"
  else
    fail "$4 was refused without naming zone $2 and '$3': $out"
  fi
}
# $1 a case name. Prints a copy of the fixture locks to change.
locks_for() {
  cp -r "$locks" "$work/locks-$1"
  printf '%s\n' "$work/locks-$1"
}
case_dir="$(locks_for missing)"
fixture_lock "$case_dir" smoke_c "$content_a" "$core_id"
refuses_levels "$case_dir" smoke_c "build volume ${level_prefix}smoke_c is not on this daemon" "a lock with no build volume"
if docker volume inspect "${level_prefix}smoke_c" >/dev/null 2>&1; then
  docker volume rm "${level_prefix}smoke_c" >/dev/null 2>&1 || true
  fail "the refused build created volume ${level_prefix}smoke_c"
else
  pass "the refused build created no volume"
fi
case_dir="$(locks_for content)"
fixture_lock "$case_dir" smoke_a "$(printf 'c%.0s' {1..64})" "$core_id"
refuses_levels "$case_dir" smoke_a "holds content_sha256 $content_a and the lock holds" "a manifest whose content_sha256 is not the lock's"
level_vols+=("${level_prefix}smoke_t")
docker volume create "${level_prefix}smoke_t" >/dev/null
fixture_tree "${level_prefix}smoke_t" smoke_t
fixture_manifest "${level_prefix}smoke_t" "$content_a"
docker run --rm -m 1g --cpus 1 --network none --user root -v "${level_prefix}smoke_t:/level" \
  --entrypoint bash "$CORE_IMAGE" -c 'printf "added after the manifest\n" >/level/db/added'
case_dir="$(locks_for tree)"
fixture_lock "$case_dir" smoke_t "$content_a" "$core_id"
refuses_levels "$case_dir" smoke_t "does not hash to the" "a tree that is not its manifest's"
case_dir="$(locks_for core)"
fixture_lock "$case_dir" smoke_a "$content_a" "sha256:$(printf '0%.0s' {1..64})"
refuses_levels "$case_dir" smoke_a "its lock was built on core image sha256:0000" "a lock built on another core image"
mkdir "$work/locks-none"
if out="$(LEVEL_LOCKS_DIR="$work/locks-none" release_from "$infra" 2>&1)"; then
  fail "a locks directory with no lock was accepted"
elif grep -qF "holds no <zone>.lock.json" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
  pass "a locks directory with no lock is refused before a build"
else
  fail "a locks directory with no lock was refused without saying why: $out"
fi

# A boot script that cannot be copied leaves the build with a missing file the
# digest list does not name, so the build must stop, with no image left. The
# script is a committed symlink to nothing, so the checkout is clean and the
# copy fails whoever runs the self-test.
copy_release_files "$work/unread"
ln -sf "$work/gone" "$work/unread/images/plugins/level-args.sh"
git init -q "$work/unread"
git_fixture -C "$work/unread" add -A
git_fixture -C "$work/unread" commit -q -m fixture
if out="$(release_from "$work/unread" 2>&1)"; then
  fail "a boot script that cannot be copied was accepted"
elif grep -qF "level-args.sh" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
  pass "a boot script that cannot be copied fails the build, leaving no image"
else
  fail "a boot script that cannot be copied failed without saying which: $out"
fi

commit_checkout "$work/noscript"
git_fixture -C "$work/noscript" rm -q images/feedback-worker/worker.php
git_fixture -C "$work/noscript" commit -q -m noscript
refuses_infra "$work/noscript" "images/feedback-worker/worker.php is not tracked" "a checkout without the feedback worker's script"
commit_checkout "$work/stalelock"
sed -i 's|"guzzlehttp/guzzle": "^7.9"|"guzzlehttp/guzzle": "^7.9", "psr/log": "^3.0"|' "$work/stalelock/images/feedback-worker/composer.json"
git_fixture -C "$work/stalelock" commit -q -a -m stalelock
refuses_infra "$work/stalelock" "could not install the feedback worker's vendor/ from its composer.lock" "a worker whose composer.lock no longer matches composer.json"

commit_checkout "$work/badpit"
printf '\n' >> "$work/badpit/designer/pit/pit_index.json"
git_fixture -C "$work/badpit" commit -q -a -m pit
if out="$(release_from "$work/badpit" 2>&1)"; then
  fail "a pit index that differs from pit.sha256 was accepted"
elif grep -qF "differs from its pit.sha256" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
  pass "a pit index that differs from pit.sha256 is refused before a build"
else
  fail "a pit index that differs from pit.sha256 was refused without saying why: $out"
fi

# $1 a checkout, built with the default locks directory.
release_default_locks() {
  (
    unset LEVEL_LOCKS_DIR
    release_from "$1"
  )
}
commit_checkout "$work/tracked"
mkdir "$work/tracked/designer/levels"
cp "$locks"/*.lock.json "$work/tracked/designer/levels/"
git_fixture -C "$work/tracked" add -A
git_fixture -C "$work/tracked" commit -q -m locks
fixture_lock "$work/tracked/designer/levels" smoke_z "$content_a" "$core_id"
if out="$(release_default_locks "$work/tracked" 2>&1)"; then
  fail "a lock that is not tracked was accepted"
elif grep -qF "designer/levels/smoke_z.lock.json is not tracked" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
  pass "an untracked lock in designer/levels is refused by name, before a build"
else
  fail "an untracked lock was refused without naming it: $out"
fi
rm "$work/tracked/designer/levels/smoke_z.lock.json"
if ! out="$(release_default_locks "$work/tracked" 2>&1)"; then
  fail "the build with the committed locks of the default directory failed: $out"
else
  ref="$(sed -n 's/^release image \([^ ]*\) (.*/\1/p' <<<"$out")"
  tracked_levels="$(docker image inspect --format '{{index .Config.Labels "org.riftal.levels"}}' "$ref")"
  if [[ "$tracked_levels" == smoke_a=$content_a:*,smoke_b=$content_b:* ]]; then
    pass "the locks committed in designer/levels are baked when the default directory is read"
  else
    fail "the build from the default directory labels its levels '$tracked_levels'"
  fi
  docker image rm "$ref" >/dev/null
fi

if out="$(release_from "$infra" 2>&1)"; then
  pass "the release image builds from a checkout with an untracked file"
else
  fail "the build failed: $out"
fi

if ! docker image inspect "$image:$tag" >/dev/null 2>&1; then
  fail "$image:$tag is not on the daemon"
else
  pass "$image:$tag is on the daemon"
  if docker image inspect "$image:latest" >/dev/null 2>&1; then
    fail "a latest tag exists"
  else
    pass "no latest tag exists"
  fi
  mismatch=0
  for name in "${REQUIRED_PHARS[@]}" "${SHIPPED_PLUGINS[@]}" RiftalCapture.php; do
    src="$phars/$name"
    [ -f "$src" ] || src="$DIR/../images/plugins/$name"
    want="$(sha256sum "$src" | cut -d' ' -f1)"
    got="$(docker run --rm -m 1g --cpus 1 --entrypoint sha256sum "$image:$tag" "/opt/riftal/plugins/$name" | cut -d' ' -f1 || true)"
    [ "$got" = "$want" ] || mismatch=$((mismatch + 1))
  done
  if [ "$mismatch" -eq 0 ]; then
    pass "every phar and script plugin in /opt/riftal/plugins matches its source sha256"
  else
    fail "$mismatch file(s) in /opt/riftal/plugins are not the ones given"
  fi
  want_list="$(printf '/opt/riftal/plugins/%s\n' "${REQUIRED_PHARS[@]}" "${SHIPPED_PLUGINS[@]}" RiftalDownstreamLimit.php RiftalCapture.php | sort -u)"
  got_list="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c 'find /opt/riftal/plugins -mindepth 1 | sort')"
  if [ "$got_list" = "$want_list" ]; then
    pass "/opt/riftal/plugins holds exactly the required phars and script plugins"
  else
    fail "/opt/riftal/plugins holds: $got_list"
  fi
  # riftal-deploy.sh cannot be sourced, so its check is read out of it.
  # $1 a tag. Prints what the host's check prints, then its exit status.
  deployer_check() {
    (
      set +e
      # shellcheck disable=SC2034
      IMAGE="$image"
      eval "$(sed -n -e '/^# dev-plugins begin$/,/^# dev-plugins end$/p' -e '/^dev_plugins_in_image() {$/,/^}$/p' "$DIR/riftal-deploy.sh")"
      dev_plugins_in_image "$1"
      echo "exit $?"
    )
  }
  got="$(deployer_check "$tag")"
  if [ "$got" = "exit 0" ]; then
    pass "the host deployer reads the release image's plugin folder and finds no dev plugin"
  else
    fail "the host deployer reads the release image's plugin folder as: $got"
  fi
  printf 'FROM %s\nCOPY --chown=0:0 DesignBridge.phar /opt/riftal/plugins/\n' "$image:$tag" >"$work/designbridge/Dockerfile"
  docker build -q -t "$image:devplugin" "$work/designbridge" >/dev/null
  got="$(deployer_check devplugin)"
  if [ "$got" = $'DesignBridge.phar\nexit 0' ] \
    && [ "$(docker image inspect --format '{{index .Config.Labels "org.riftal.phars"}}' "$image:devplugin")" = "$(docker image inspect --format '{{index .Config.Labels "org.riftal.phars"}}' "$image:$tag")" ]; then
    pass "the host deployer names a DesignBridge.phar in an image whose labels do not"
  else
    fail "the host deployer reads an image holding DesignBridge.phar as: $got"
  fi
  docker image rm "$image:devplugin" >/dev/null 2>&1 || true
  want_capture="RiftalCapture.php=$(sha256sum "$DIR/../images/plugins/RiftalCapture.php" | cut -d' ' -f1)"
  phars_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.phars"}}' "$image:$tag" | tr , '\n')"
  if grep -qxF -- "$want_capture" <<<"$phars_label"; then
    pass "org.riftal.phars records the sha256 of RiftalCapture.php"
  else
    fail "org.riftal.phars lacks $want_capture: $phars_label"
  fi
  health="$(docker image inspect --format '{{json .Config.Healthcheck}}' "$image:$tag" | jq -c '[.Test, .Interval, .Timeout, .StartPeriod, .Retries]')"
  if [ "$health" = '[["CMD","php","/opt/riftal/boot/raknet-ping.php"],30000000000,10000000000,180000000000,3]' ]; then
    pass "the healthcheck is the RakNet ping every 30 s, timeout 10 s, start period 180 s, 3 retries"
  else
    fail "the image's healthcheck is $health"
  fi
  os="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c '. /etc/os-release && echo "$ID $VERSION_ID"')"
  if [ "$os" = "ubuntu 24.04" ]; then
    pass "the image is ubuntu 24.04"
  else
    fail "the image is $os, not ubuntu 24.04"
  fi
  user="$(docker image inspect --format '{{.Config.User}}' "$image:$tag")"
  if [ "$user" = pocketmine ]; then
    pass "the image's configured user is pocketmine"
  else
    fail "the image runs as '$user'"
  fi
  # The revision label is inherited from the base, so it names the core build
  # the layers came from; the org.riftal.core-image label only records the
  # argument the script passed.
  revision="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image:$tag")"
  if [ "$revision" = "$sha" ]; then
    pass "the image is built on the pinned core revision"
  else
    fail "the image is built on core revision '$revision', not the pinned $sha"
  fi
  label_game="$(docker image inspect --format '{{index .Config.Labels "org.riftal.game-commit"}}' "$image:$tag")"
  if [ "$label_game" = "$GAME_COMMIT" ]; then
    pass "the image names the riftal-game commit in org.riftal.game-commit"
  else
    fail "org.riftal.game-commit is '$label_game', not $GAME_COMMIT"
  fi
  label_infra="$(docker image inspect --format '{{index .Config.Labels "org.riftal.infra-commit"}}' "$image:$tag")"
  if [ "$label_infra" = "$infra_sha" ]; then
    pass "the image names the riftal-infra commit in org.riftal.infra-commit"
  else
    fail "org.riftal.infra-commit is '$label_infra', not $infra_sha"
  fi
  label_grants="$(docker image inspect --format '{{index .Config.Labels "org.riftal.grants-sha256"}}' "$image:$tag")"
  if [ "$label_grants" = "$(sha256sum "$GRANTS_SQL" | cut -d' ' -f1)" ]; then
    pass "the image records the sha256 of grants.sql in org.riftal.grants-sha256"
  else
    fail "org.riftal.grants-sha256 is '$label_grants', not the sha256 of the given grants.sql"
  fi
  grants_files="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c 'find / -xdev -name grants.sql 2>/dev/null; true')"
  if [ -z "$grants_files" ]; then
    pass "the image holds no grants.sql"
  else
    fail "grants.sql in the image: $grants_files"
  fi
  unowned="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c 'find /opt/riftal/plugins -type f \( ! -user root -o ! -perm 444 \)')"
  if [ -z "$unowned" ]; then
    pass "every file in /opt/riftal/plugins is owned by root and mode 444"
  else
    fail "file(s) not owned by root or not mode 444: $unowned"
  fi
  dirs="$(docker run --rm -m 1g --cpus 1 --entrypoint stat "$image:$tag" -c '%n %U %a' /opt/riftal /opt/riftal/plugins)"
  want_dirs="$(printf '%s\n' '/opt/riftal root 755' '/opt/riftal/plugins root 755')"
  if [ "$dirs" = "$want_dirs" ]; then
    pass "/opt/riftal and /opt/riftal/plugins are owned by root and mode 755"
  else
    fail "the directories are: $dirs"
  fi
  writable="$(docker run --rm -m 1g --cpus 1 --user pocketmine --entrypoint sh "$image:$tag" -c 'for p in /opt/riftal /opt/riftal/plugins /opt/riftal/plugins/*; do [ -w "$p" ] && echo "$p"; done; true')"
  if [ -z "$writable" ]; then
    pass "pocketmine can write none of /opt/riftal, /opt/riftal/plugins or a file in it"
  else
    fail "pocketmine can write: $writable"
  fi
  pack_dir=/opt/riftal/resource_packs
  want_sums="$(cd "$DIR/../images/plugins/resource_packs" && sha256sum "${resource_packs[@]}" | awk '{sub(/^\*/, "", $2); print $2 "=" $1}')"
  got_sums="$(docker run --rm -m 1g --cpus 1 --workdir "$pack_dir" --entrypoint sha256sum "$image:$tag" "${resource_packs[@]}" | awk '{print $2 "=" $1}' || true)"
  label_sums="$(docker image inspect --format '{{index .Config.Labels "org.riftal.resource-packs"}}' "$image:$tag" | tr , '\n')"
  if [ "$got_sums" = "$want_sums" ] && [ "$label_sums" = "$want_sums" ]; then
    pass "the image holds the committed resource packs and names each sha256 in org.riftal.resource-packs"
  else
    fail "resource packs in the image: $got_sums, label: $label_sums, committed: $want_sums"
  fi
  want_packs="$({ printf '%s\n' "$pack_dir"; printf "$pack_dir/%s\n" "${resource_packs[@]}" "${resource_packs[@]/%/.sha256}" resource_packs.yml stage-resource-pack.sh; } | sort)"
  got_packs="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c "find $pack_dir | sort")"
  pack_modes="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c "find $pack_dir \( -type f ! -user root -o -type f ! -perm 444 -o -type d ! -user root -o -type d ! -perm 755 \)")"
  pack_writable="$(docker run --rm -m 1g --cpus 1 --user pocketmine --entrypoint sh "$image:$tag" -c "for p in $pack_dir $pack_dir/*; do [ -w \"\$p\" ] && echo \"\$p\"; done; true")"
  if [ "$got_packs" = "$want_packs" ] && [ -z "$pack_modes" ] && [ -z "$pack_writable" ]; then
    pass "$pack_dir holds exactly the packs, their sha256 files, the yml and the staging script, read-only to pocketmine"
  else
    fail "$pack_dir holds: $got_packs / wrong owner or mode: $pack_modes / writable: $pack_writable"
  fi
  # A phar under /plugins would be hidden by a mount or outlived by a reused
  # volume, so the tag would not decide which build runs.
  volume_phars="$(docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag" -c 'find /plugins -name "*.phar"')"
  if [ -z "$volume_phars" ]; then
    pass "/plugins in the image holds no phar"
  else
    fail "phar(s) under /plugins: $volume_phars"
  fi

  # $@ a command to run in the image as its configured user.
  in_image() { docker run --rm -m 1g --cpus 1 --network none --entrypoint "$1" "$image:$tag" "${@:2}"; }
  want_index="$(sha256sum "$DIR/../designer/world_index.json" | cut -d' ' -f1)"
  got_index="$(in_image sha256sum /etc/riftal/world_index.json | cut -d' ' -f1)"
  if [ "$got_index" = "$want_index" ]; then
    pass "/etc/riftal/world_index.json is designer/world_index.json byte for byte"
  else
    fail "the image's world index is $got_index, not $want_index"
  fi
  config_names=(RiftalAccounts RiftalCells RiftalEconomy RiftalEffects RiftalFeedback RiftalGangs RiftalItems RiftalMines RiftalPlots RiftalRanks RiftalRares RiftalRiots RiftalWelcome)
  got_files="$(in_image find /opt/riftal/plugin_data -type f | LC_ALL=C sort || true)"
  differs=""
  all_configs=""
  for name in "${config_names[@]}"; do
    src="$(plugin_config "$name")"
    baked="$(in_image cat "/opt/riftal/plugin_data/$name/config.yml" || true)"
    all_configs+="$baked"$'\n'
    [ "$(grep -v '^[[:space:]]*#' "$src" | grep -vE '^  (host|schema): |^build: ')" = "$(grep -vE '^  (host|schema): |^build: ' <<<"$baked")" ] \
      && [ "$(grep -E '^  (host|schema): ' <<<"$baked")" = $'  host: ""\n  schema: ""' ] || differs+=" $name"
  done
  if [ "$got_files" = "$(printf '/opt/riftal/plugin_data/%s/config.yml\n' "${config_names[@]}")" ] && [ -z "$differs" ]; then
    pass "the thirteen baked configs equal their sources but for comments, a blank host and schema and the feedback build line"
  else
    fail "the baked configs differ:$differs, files: $got_files"
  fi
  feedback_config="$(in_image cat /opt/riftal/plugin_data/RiftalFeedback/config.yml || true)"
  if [ "$(grep -c '^build: ' <<<"$feedback_config")" = 1 ] && grep -qx "build: \"$tag\"" <<<"$feedback_config" \
    && grep -qx 'ai: true' <<<"$feedback_config" && grep -qx 'safety_reader: true' <<<"$feedback_config"; then
    pass "RiftalFeedback's baked config names this release's tag as its build, with ai and safety_reader on"
  else
    fail "RiftalFeedback's baked config is: $feedback_config"
  fi
  if grep -q '^database:$' <<<"$all_configs" && ! grep -qE '^[[:space:]]*#|riftal_dev|"mysql"' <<<"$all_configs"; then
    pass "no baked config holds a comment line, riftal_dev or \"mysql\""
  else
    fail "dev-stack text in a baked config: $(grep -E '^[[:space:]]*#|riftal_dev|"mysql"' <<<"$all_configs" | head -5)"
  fi
  mismatch=0
  for name in "${boot_scripts[@]}"; do
    want="$(sha256sum "$DIR/../images/plugins/$name" | cut -d' ' -f1)"
    got="$(in_image sha256sum "/opt/riftal/boot/${name##*/}" | cut -d' ' -f1 || true)"
    [ "$got" = "$want" ] || mismatch=$((mismatch + 1))
  done
  if [ "$mismatch" -eq 0 ]; then
    pass "the seven boot files in /opt/riftal/boot are the files in images/plugins byte for byte"
  else
    fail "$mismatch boot file(s) differ from images/plugins"
  fi

  want_pit="$(cd "$DIR/../designer/pit" && sha256sum pit.sha256 pit_index.json mine_sets/*.bin)"
  got_pit="$(in_image bash -c 'cd /etc/riftal/pit && sha256sum pit.sha256 pit_index.json mine_sets/*.bin' || true)"
  if [ "$got_pit" = "$want_pit" ]; then
    pass "/etc/riftal/pit holds designer/pit's manifest, index and mine sets byte for byte"
  else
    fail "/etc/riftal/pit holds: $got_pit"
  fi

  want_zones="$(ls "$locks" | sed 's/\.lock\.json$//')"
  got_zones="$(in_image ls /etc/riftal/levels)"
  if [ "$got_zones" = "$want_zones" ]; then
    pass "/etc/riftal/levels holds exactly the locked zones"
  else
    fail "/etc/riftal/levels holds '$got_zones', the locks name '$want_zones'"
  fi
  want_levels=""
  for zone in $want_zones; do
    want_content="$content_a"
    [ "$zone" = smoke_a ] || want_content="$content_b"
    in_image cat "/etc/riftal/levels/$zone/level-manifest.json" >"$work/manifest-$zone"
    got_tree="$(in_image bash -c "cd /etc/riftal/levels/$zone && find . -type f ! -path ./level-manifest.json -printf '%P\\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d' ' -f1")"
    if [ "$(manifest_digest "$work/manifest-$zone" tree_sha256)" = "$got_tree" ] \
      && [ "$(manifest_digest "$work/manifest-$zone" content_sha256)" = "$want_content" ]; then
      pass "zone $zone in the image hashes to its manifest and carries its lock's content_sha256"
    else
      fail "zone $zone in the image hashes to $got_tree, its manifest: $(cat "$work/manifest-$zone")"
    fi
    want_levels+="${want_levels:+,}$zone=$want_content:$got_tree"
  done
  label_index="$(docker image inspect --format '{{index .Config.Labels "org.riftal.world-index-sha256"}}' "$image:$tag")"
  label_levels="$(docker image inspect --format '{{index .Config.Labels "org.riftal.levels"}}' "$image:$tag")"
  if [ "$label_index" = "$want_index" ]; then
    pass "org.riftal.world-index-sha256 is the index's sha256"
  else
    fail "org.riftal.world-index-sha256 is '$label_index', not $want_index"
  fi
  if [ "$label_levels" = "$want_levels" ]; then
    pass "org.riftal.levels records each zone's content_sha256 and tree_sha256"
  else
    fail "org.riftal.levels is '$label_levels', not '$want_levels'"
  fi

  want_list="$(printf '%s\n' "/etc/riftal/world_index.json" "/etc/riftal/levels/smoke_a/level-manifest.json" "/etc/riftal/levels/smoke_b/level-manifest.json")"
  got_list="$(in_image cut -d' ' -f3- /opt/riftal/boot/etc-riftal.sha256)"
  if in_image sha256sum -c --quiet /opt/riftal/boot/etc-riftal.sha256 >/dev/null 2>&1 && [ "$got_list" = "$want_list" ]; then
    pass "etc-riftal.sha256 lists the index and each zone's manifest, and /etc/riftal checks against it"
  else
    fail "etc-riftal.sha256 lists: $got_list"
  fi

  odd_files="$(in_image find /etc/riftal /opt/riftal/boot -type f \( ! -user root -o \( ! -name '*.sh' ! -perm 444 \) -o \( -name '*.sh' ! -perm 555 \) \))"
  odd_dirs="$(in_image find /etc/riftal /opt/riftal/boot -type d \( ! -user root -o ! -perm 755 \))"
  if [ -z "$odd_files$odd_dirs" ]; then
    pass "everything under /etc/riftal and /opt/riftal/boot is root-owned, files 444, scripts 555, directories 755"
  else
    fail "not root-owned or not the expected mode: $odd_files $odd_dirs"
  fi
  writable="$(in_image find /etc/riftal /opt/riftal/boot -writable)"
  if [ -z "$writable" ]; then
    pass "pocketmine can write nothing under /etc/riftal or /opt/riftal/boot"
  else
    fail "pocketmine can write: $writable"
  fi

  worker=/opt/riftal/feedback-worker
  src_worker="$infra/images/feedback-worker"
  label_worker="$(docker image inspect --format '{{index .Config.Labels "org.riftal.feedback-worker"}}' "$image:$tag")"
  got_worker="$(in_image bash -c "cd $worker && find . -type f -printf '%P\\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d' ' -f1")"
  if [[ "$label_worker" =~ ^[0-9a-f]{64}$ ]] && [ "$label_worker" = "$got_worker" ]; then
    pass "org.riftal.feedback-worker is the sha256 of the worker's tree in the image, vendor/ included"
  else
    fail "org.riftal.feedback-worker is '$label_worker' and the tree in the image hashes to '$got_worker'"
  fi
  got_top="$(in_image ls -A "$worker" | LC_ALL=C sort | tr '\n' ' ')"
  if [ "$got_top" = "composer.json composer.lock src vendor worker.php " ]; then
    pass "$worker holds composer.json, composer.lock, src, vendor and worker.php, and no untracked file"
  else
    fail "$worker holds: $got_top"
  fi
  want_worker="$(cd "$src_worker" && sha256sum composer.json composer.lock worker.php src/* | LC_ALL=C sort -k2)"
  got_worker_files="$(in_image bash -c "cd $worker && sha256sum composer.json composer.lock worker.php src/* | LC_ALL=C sort -k2" || true)"
  if [ -n "$want_worker" ] && [ "$got_worker_files" = "$want_worker" ]; then
    pass "the worker's script, its lock and its src are the tracked files byte for byte"
  else
    fail "the worker's files in the image differ from images/feedback-worker: $got_worker_files"
  fi
  odd_files="$(in_image find $worker -type f \( ! -user root -o ! -perm 444 \))"
  odd_dirs="$(in_image find $worker -type d \( ! -user root -o ! -perm 755 \))"
  writable="$(in_image find $worker -writable)"
  if [ -z "$odd_files$odd_dirs$writable" ]; then
    pass "everything under $worker is root-owned, files 444, directories 755, and pocketmine can write none of it"
  else
    fail "not root-owned, not the expected mode or writable: $odd_files $odd_dirs $writable"
  fi
  want_packages="$(jq -r '.packages[].name' "$src_worker/composer.lock" | LC_ALL=C sort)"
  got_packages="$(in_image cat $worker/vendor/composer/installed.json | jq -r '.packages[].name' | LC_ALL=C sort)"
  if [ -n "$want_packages" ] && [ "$got_packages" = "$want_packages" ]; then
    pass "vendor/ holds the packages composer.lock names for production and no development package"
  else
    fail "vendor/ holds '$got_packages' and composer.lock names '$want_packages'"
  fi
  tests="$(in_image find $worker \( -type d \( -iname test -o -iname tests -o -iname spec -o -iname '*.Tests' \) -o -type f \( -name '*Test.php' -o -name selftest.sh -o -name 'phpunit*' \) \))"
  if [ -z "$tests" ]; then
    pass "$worker holds no test directory, test class, phpunit file or self-test"
  else
    fail "test file(s) in the worker: $tests"
  fi
  secrets="$({ in_image grep -rEo "$SECRET_RE" $worker /opt/riftal/start-release.sh || true; } | unlisted_secrets)"
  secret_files="$(in_image find $worker -type f \( -name anthropic_api_key -o -name alert_webhook -o -name '*.env' -o -name '.env*' \))"
  if [ -z "$secrets$secret_files" ]; then
    pass "no key, webhook or secret file is in $worker"
  else
    fail "a key, webhook or secret file in the image: $secrets $secret_files"
  fi
  scan="$work/secret-scan"
  mkdir "$scan"
  printf 'const A = "https://discord.com/api/webhooks/1234567890/canary-test-token";\n' >"$scan/only-test.php"
  printf 'const A = "https://discord.com/api/webhooks/1234567890/canary-test-token", B = "https://discord.com/api/webhooks/987654321/abcDEF-ghi_JKL";\n' >"$scan/same-line.php"
  printf 'const A = "https://discord.com/api/webhooks/1234567890/canary-test-token";\nconst B = "https://discordapp.com/api/webhooks/1234567890/canary-test-token-2";\n' >"$scan/other-line.php"
  printf 'const A = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz";\n' >"$scan/key.php"
  if [ "$(grep -rEo "$SECRET_RE" "$scan" | unlisted_secrets | sed 's|.*/||' | tr '\n' ' ')" = "key.php other-line.php same-line.php " ]; then
    pass "the secret scan lets the worker's one test address through and catches any other address, on the same line or not, and a key"
  else
    fail "the secret scan names: $(grep -rEo "$SECRET_RE" "$scan" | unlisted_secrets | tr '\n' ' ')"
  fi
  # The phar argument names no file, so the script stops at its first read of
  # the model's texts, with no key and no database to reach.
  if worker_out="$(in_image php $worker/worker.php /nonexistent/RiftalFeedback.phar /nonexistent 2>"$work/worker.err")"; then
    worker_status=0
  else
    worker_status=$?
  fi
  if [ "$worker_status" = 1 ] && [ ! -s "$work/worker.err" ] && [ "$(wc -l <<<"$worker_out")" = 1 ] \
    && grep -qE '^\{"at":"[0-9TZ:-]+","status":"died","error":"RuntimeException Model\.php:[0-9]+"\}$' <<<"$worker_out"; then
    pass "worker.php loads in the image with no key and no database, and ends with its one died line and exit 1"
  else
    fail "worker.php ended with status $worker_status, output '$worker_out', stderr '$(cat "$work/worker.err")'"
  fi
  core_entry="$(docker image inspect --format '{{json .Config.Entrypoint}}' "$CORE_IMAGE")"
  release_cmd="$(docker image inspect --format '{{json .Config.Cmd}} {{json .Config.Entrypoint}}' "$image:$tag")"
  if [ "$release_cmd" = "[\"/opt/riftal/start-release.sh\"] $core_entry" ] \
    && ! in_image grep -rqF feedback-worker /opt/riftal/start-release.sh /opt/riftal/boot; then
    pass "the image's command is start-release.sh with the core's entrypoint, and neither names the worker"
  else
    fail "the image's command and entrypoint are: $release_cmd"
  fi
fi

if ! docker image inspect "$bimage:$tag" >/dev/null 2>&1; then
  fail "$bimage:$tag is not on the daemon"
else
  pass "$bimage:$tag is on the daemon, under the release image's tag"
  # $1 a command to run in the ops image in place of its own command, which is
  # the backup loop.
  in_b() { docker run --rm -m 1g --cpus 1 --network none --entrypoint "$1" "$bimage:$tag" "${@:2}"; }
  label_of() { docker image inspect --format "{{index .Config.Labels \"$2\"}}" "$1"; }
  sums_of() { local f; for f in "$@"; do printf '%s  %s\n' "$(sha256sum "${f%%:*}" | cut -d' ' -f1)" "${f#*:}"; done; }
  want_src=()
  for rel in "${HOST_SCRIPTS[@]}" deploy/write-latency-probe.php migrations/README.md images/README.md; do
    want_src+=("$infra/$rel:ops/$rel")
  done
  for f in $(git -C "$infra" ls-files -- 'deploy/*.md'); do want_src+=("$infra/$f:ops/$f"); done
  for f in "$locks"/*.lock.json; do want_src+=("$f:ops/designer/levels/${f##*/}"); done
  for f in "$migrations"/*.sql; do want_src+=("$f:sql/migrations/${f##*/}"); done
  want_src+=("$GRANTS_SQL:sql/grants.sql")
  want_sums="$(sums_of "${want_src[@]}" | LC_ALL=C sort -k2)"
  got_sums="$(in_b cat /opt/riftal/ops.sha256)"
  got_files="$(in_b find /opt/riftal -type f | LC_ALL=C sort)"
  want_files="$({ sed 's|^[0-9a-f]*  |/opt/riftal/|' <<<"$want_sums"; echo /opt/riftal/ops.sha256; } | LC_ALL=C sort)"
  if [ "$got_sums" = "$want_sums" ] && [ "$got_files" = "$want_files" ]; then
    pass "ops.sha256 holds the sha256 of each source file and covers every file under /opt/riftal"
  else
    fail "ops.sha256 holds: $got_sums"
  fi
  if [ -z "$(in_b find /opt/riftal -name untracked-runbook.md)" ]; then
    pass "an untracked deploy/*.md is not in the ops image"
  else
    fail "the ops image carries an untracked deploy/*.md"
  fi
  bos="$(in_b sh -c '. /etc/os-release && echo "$ID $VERSION_ID"')"
  if [ "$bos" = "ubuntu 24.04" ]; then
    pass "the ops image is ubuntu 24.04"
  else
    fail "the ops image is $bos, not ubuntu 24.04"
  fi
  if in_b sh -c 'cd /opt/riftal && sha256sum -c --quiet ops.sha256' >/dev/null 2>&1; then
    pass "ops.sha256 verifies the tree and the SQL in the image"
  else
    fail "ops.sha256 does not verify in the image"
  fi
  odd_files="$(in_b find /opt/riftal -type f \( ! -user root -o ! -group root -o \( ! -name '*.sh' ! -perm 444 \) -o \( -name '*.sh' ! -perm 555 \) \))"
  odd_dirs="$(in_b find /opt/riftal -type d \( ! -user root -o ! -group root -o ! -perm 755 \))"
  if [ -z "$odd_files$odd_dirs" ]; then
    pass "everything under /opt/riftal in the ops image is root-owned, files 444, scripts 555, directories 755"
  else
    fail "not root-owned or not the expected mode: $odd_files $odd_dirs"
  fi
  same=1
  for name in infra-commit game-commit grants-sha256; do
    got="$(label_of "$bimage:$tag" "org.riftal.$name")"
    [ -n "$got" ] && [ "$got" = "$(label_of "$image:$tag" "org.riftal.$name")" ] || same=$name
  done
  if [ "$same" = 1 ]; then
    pass "the ops image's infra-commit, game-commit and grants-sha256 labels equal the release image's"
  else
    fail "the ops image's org.riftal.$same differs from the release image's"
  fi
  in_b_grants="$(in_b sha256sum /opt/riftal/sql/grants.sql | cut -d' ' -f1)"
  if [ -n "$in_b_grants" ] && [ "$(label_of "$bimage:$tag" org.riftal.grants-sha256)" = "$in_b_grants" ] \
    && [ "$(label_of "$image:$tag" org.riftal.grants-sha256)" = "$in_b_grants" ]; then
    pass "both images' grants-sha256 label is the sha256 of the grants.sql inside the ops image"
  else
    fail "a grants-sha256 label is not the sha256 of the ops image's grants.sql, $in_b_grants"
  fi
  want_migrations="$(cd "$migrations" && sha256sum -- *.sql | sha256sum | cut -d' ' -f1)"
  if [ "$(label_of "$bimage:$tag" org.riftal.migrations-sha256)" = "$want_migrations" ]; then
    pass "org.riftal.migrations-sha256 is the sha256 of the sorted sha256sum list of the migrations"
  else
    fail "org.riftal.migrations-sha256 is not $want_migrations"
  fi
  if [ "$(label_of "$bimage:$tag" org.riftal.ops-sha256)" = "$(sha256sum <<<"$got_sums" | cut -d' ' -f1)" ]; then
    pass "org.riftal.ops-sha256 is the sha256 of ops.sha256"
  else
    fail "org.riftal.ops-sha256 is not the sha256 of ops.sha256"
  fi
  bid="$(docker image inspect --format '{{.Id}}' "$bimage:$tag")"
  if [ "$(label_of "$image:$tag" org.riftal.backup-image)" = "$bid" ]; then
    pass "the release image's org.riftal.backup-image is the ops image's id"
  else
    fail "org.riftal.backup-image is not $bid"
  fi
  cmd="$(docker image inspect --format '{{json .Config.Cmd}} {{json .Config.Entrypoint}}' "$bimage:$tag")"
  if [ "$cmd" = '["/opt/riftal/ops/deploy/backup-loop.sh"] null' ]; then
    pass "the ops image's command is backup-loop.sh and it sets no entrypoint"
  else
    fail "the ops image's command and entrypoint are: $cmd"
  fi
fi

if out="$(release_from "$infra" 2>&1)"; then
  fail "a second build of the same tag was accepted"
elif grep -qF "is immutable" <<<"$out"; then
  pass "a tag that exists is refused"
else
  fail "a repeated tag was refused without saying why: $out"
fi
docker image rm "$image:$tag" >/dev/null 2>&1 || true
if out="$(release_from "$infra" 2>&1)"; then
  fail "a build over an existing ops image tag was accepted"
elif grep -qF "$bimage:$tag already exists" <<<"$out" && [ -z "$(docker image ls -q "$image")" ]; then
  pass "an ops image tag that exists is refused before a build"
else
  fail "an existing ops image tag was refused without saying why: $out"
fi

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed: the release image is built, tagged and refused as specified.\n' "$PASSES"

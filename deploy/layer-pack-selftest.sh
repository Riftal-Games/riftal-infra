#!/usr/bin/env bash
# Self-test for pack_layers in release-image.sh (riftal-infra#1847): the tars
# the release image's layers are made of. The same files make the same bytes
# when they are packed later, from files with other modification times and
# under another umask, a changed file changes its own layer's tar and no other,
# and every entry, the directories above a layer's own included, has root as
# owner, one fixed time and, for a directory, mode 0755. The suite then runs
# against copies of the script that each leave one of those out, and each copy
# must fail it. No daemon is involved.
set -euo pipefail
export TZ=UTC

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
PASSES=0
FAILURES=0

TARS=(levels resource-packs feedback-worker plugins scripts plugin-data)

# $1 a context directory. Lays out what the baking steps leave in a release
# build's context, with the modes release-image.sh gives them.
make_context() {
  local ctx="$1"
  mkdir -p "$ctx/etc/levels/pit" "$ctx/resource_packs" "$ctx/feedback-worker/src" "$ctx/plugins" "$ctx/boot/restart" "$ctx/plugin_data/RiftalMines"
  printf 'level\n' > "$ctx/etc/levels/pit/data"
  printf 'index\n' > "$ctx/etc/world_index.json"
  printf 'pack\n' > "$ctx/resource_packs/one.mcpack"
  printf 'worker\n' > "$ctx/feedback-worker/worker.php"
  printf 'src\n' > "$ctx/feedback-worker/src/Class.php"
  printf 'phar\n' > "$ctx/plugins/RiftalMines.phar"
  printf 'boot\n' > "$ctx/boot/seed-levels.sh"
  printf 'gate\n' > "$ctx/boot/restart/boot-gate.sh"
  printf 'start\n' > "$ctx/start-release.sh"
  printf 'config\n' > "$ctx/plugin_data/RiftalMines/config.yml"
  find "$ctx/etc" "$ctx/resource_packs" "$ctx/feedback-worker" "$ctx/plugins" "$ctx/plugin_data" -type f -exec chmod 0444 {} +
  chmod 0555 "$ctx/boot/seed-levels.sh" "$ctx/boot/restart/boot-gate.sh" "$ctx/start-release.sh"
}

# $1 a context. Packs it in a new stage and prints the stage's parent directory,
# which holds the tars.
pack() {
  local stage
  stage="$(mktemp -d "$TMP/stage.XXXXXX")"
  pack_layers "$1" "$stage" >&2
  printf '%s\n' "$1"
}

# $1 the release-image.sh to test. Prints one PASS or FAIL line per check.
suite() (
  local script="$1" a b c name others listing bad
  # shellcheck disable=SC1090
  . "$script"
  ok() { printf 'PASS %s\n' "$1"; }
  no() { printf 'FAIL %s\n' "$1"; }

  a="$(mktemp -d "$TMP/ctx.XXXXXX")"
  make_context "$a"
  pack "$a" >/dev/null
  missing=""
  for name in "${TARS[@]}"; do [ -s "$a/$name.tar" ] || missing+=" $name.tar"; done
  [ -z "$missing" ] && ok "one tar is written for each of the six layers" || no "missing:$missing"

  sleep 2
  b="$(mktemp -d "$TMP/ctx.XXXXXX")"
  (umask 077 && make_context "$b")
  find "$b" -exec touch -d '2021-03-04 05:06:07 UTC' {} +
  (umask 077 && pack "$b" >/dev/null)
  bad=""
  for name in "${TARS[@]}"; do cmp -s "$a/$name.tar" "$b/$name.tar" || bad+=" $name"; done
  [ -z "$bad" ] && ok "the same files packed later, from other times and another umask, make the same tars" || no "tars differ:$bad"

  c="$(mktemp -d "$TMP/ctx.XXXXXX")"
  make_context "$c"
  chmod 0644 "$c/plugins/RiftalMines.phar"
  printf 'phar changed\n' > "$c/plugins/RiftalMines.phar"
  chmod 0444 "$c/plugins/RiftalMines.phar"
  pack "$c" >/dev/null
  bad=""
  others=""
  for name in "${TARS[@]}"; do
    if cmp -s "$a/$name.tar" "$c/$name.tar"; then others+=" $name"; else bad+=" $name"; fi
  done
  [ "$bad" = " plugins" ] && ok "a changed plugin changes the plugins tar alone, so the layers above it keep their digests" || no "changed:$bad unchanged:$others"

  listing="$(tar -tvf "$a/levels.tar" --numeric-owner --full-time | awk '{print $1, $2, $4, $5, $6}')"
  if [ "$(grep -c . <<<"$listing")" -eq 6 ] && ! grep -qv '^[d-][r-][w-][x-][r-][w-][x-][r-][w-][x-] 0/0 2000-01-01 00:00:00' <<<"$listing"; then
    ok "every entry of the levels tar belongs to root and carries the fixed time"
  else
    no "levels tar entries: $(tr '\n' '|' <<<"$listing")"
  fi
  [ "$(awk '{print $6}' <<<"$(tar -tvf "$a/levels.tar" | sed -n 1,2p)" | tr '\n' ' ')" = "etc/ etc/riftal/ " ] \
    && ok "the levels tar holds the directories above its own first, so unpacking creates none with the time of the build" || no "levels tar starts: $(tar -tf "$a/levels.tar" | sed -n 1,2p | tr '\n' ' ')"
  bad="$(tar -tvf "$a/plugins.tar" | awk '$1 ~ /^d/ && $1 != "drwxr-xr-x" {print $6}')"
  [ -z "$bad" ] && ok "every directory is 0755 whatever the umask of the build" || no "directories not 0755: $bad"
  bad="$(tar -tvf "$b/plugins.tar" | awk '$1 ~ /^d/ && $1 != "drwxr-xr-x" {print $6}')"
  [ -z "$bad" ] && ok "every directory is 0755 when the context was made under umask 077" || no "umask 077 directories not 0755: $bad"
  listing="$(tar -tvf "$a/scripts.tar" | awk '$1 !~ /^d/ {print $1, $6}' | tr '\n' '|')"
  [ "$listing" = "-r-xr-xr-x opt/riftal/boot/restart/boot-gate.sh|-r-xr-xr-x opt/riftal/boot/seed-levels.sh|-r-xr-xr-x opt/riftal/start-release.sh|" ] \
    && ok "the scripts keep their modes" || no "scripts tar files: $listing"
)

mkdir -p "$TMP/real/deploy" "$TMP/real/images"
cp "$DIR/release-image.sh" "$TMP/real/deploy/"
cp "$DIR/../images/core-image.sh" "$DIR/../images/core-image.sha" "$TMP/real/images/"
out="$(suite "$TMP/real/deploy/release-image.sh")"
printf '%s\n' "$out"
PASSES="$(grep -c '^PASS' <<<"$out" || true)"
FAILURES="$(grep -c '^FAIL' <<<"$out" || true)"

# Each copy leaves out one thing pack_layer does, and must fail the suite.
sabotage() {
  local name="$1" expr="$2" copy result
  copy="$TMP/$name"
  mkdir -p "$copy/deploy" "$copy/images"
  cp "$DIR/../images/core-image.sh" "$DIR/../images/core-image.sha" "$copy/images/"
  sed -e "$expr" "$DIR/release-image.sh" > "$copy/deploy/release-image.sh"
  if cmp -s "$DIR/release-image.sh" "$copy/deploy/release-image.sh"; then
    printf 'FAIL the copy without %s differs from the script in nothing\n' "$name"
    FAILURES=$((FAILURES + 1))
  elif result="$(suite "$copy/deploy/release-image.sh" || true)"; grep -q '^FAIL' <<<"$result"; then
    printf 'PASS a pack without %s fails the suite\n' "$name"
    PASSES=$((PASSES + 1))
  else
    printf 'FAIL a pack without %s passed the suite\n' "$name"
    FAILURES=$((FAILURES + 1))
  fi
}
sabotage the-fixed-time 's/--mtime="\$LAYER_TIME"//'
sabotage root-as-owner 's/--owner=0 --group=0 --numeric-owner//'
sabotage the-directories-above 's/printf .%s\\0. "\$dir"/true/'
sabotage the-mode-of-directories 's/find "\$stage" -type d -exec chmod 0755 {} +/true/'

if [ "$FAILURES" -ne 0 ] || [ "$PASSES" -ne 12 ]; then
  printf '%s passed, %s failed, 12 expected\n' "$PASSES" "$FAILURES"
  exit 1
fi
printf 'all %s checks passed\n' "$PASSES"

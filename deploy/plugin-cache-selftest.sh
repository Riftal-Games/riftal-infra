#!/usr/bin/env bash
# Self-test for plugin-cache.sh. A stub packages.sh, php, composer and pharynx
# stand in for the real ones, so it builds no real plugin and needs no engine.
# The stub phar holds every input the real build reads, so two phars are equal
# only when the inputs were. The whole suite then runs against copies of the
# script with one check broken each, and every copy must fail it.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
REAL="$DIR/plugin-cache.sh"
WORKFLOW="$ROOT/.github/workflows/level-venue.yml"
TOP="$(mktemp -d)"
trap 'rm -rf "$TOP"' EXIT

FAILS=0
QUIET=0
pass() { [ "$QUIET" -eq 1 ] || printf 'PASS %s\n' "$1"; }
fail() { [ "$QUIET" -eq 1 ] || printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
same() { [ -f "$1" ] && [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }

# $1 script under test. Leaves FAILS at the number of checks that went wrong.
suite() {
  local script="$1" w
  FAILS=0
  unset STUB_PHP STUB_COMPOSER STUB_PHP_FAIL STUB_FULL_TREE
  w="$(mktemp -d "$TOP/suite.XXXXXX")"
  mkdir -p "$w/bin" "$w/src" "$w/served"

  # php and composer print the version in $STUB_PHP and $STUB_COMPOSER, and php
  # fails while $STUB_PHP_FAIL is set.
  cat > "$w/bin/php" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_PHP_FAIL:-}" ] || exit 1
printf '%s Linux' "${STUB_PHP:-8.2.1}"
STUB
  cat > "$w/bin/composer" <<'STUB'
#!/usr/bin/env bash
printf 'Composer version %s\n' "${STUB_COMPOSER:-2.8.1}"
STUB
  chmod +x "$w/bin/php" "$w/bin/composer"

  # The stub phar is the pharynx file, the PHP version, lib, contracts and the
  # plugin's tree, in a fixed order and with no path in it. $STUB_FULL_TREE
  # makes the build need the file at the game's root, which a staged root lacks.
  mkdir -p "$w/src/.github/scripts"
  cat > "$w/src/.github/scripts/packages.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$2" && pwd)"
case "$1" in
  list-plugins)
    for d in "$ROOT"/*/; do
      d="${d%/}"
      if [ -f "$d/composer.json" ] && [ -f "$d/plugin.yml" ]; then printf '%s\n' "$d"; fi
    done
    ;;
  phar)
    [ -z "${STUB_FULL_TREE:-}" ] || [ -e "$ROOT/needs-full-tree" ] || { echo "no full tree" >&2; exit 1; }
    mkdir -p "$4"
    for d in "$ROOT"/*/; do
      d="${d%/}"
      [ -f "$d/composer.json" ] && [ -f "$d/plugin.yml" ] || continue
      name="$(basename "$d")"
      printf '%s\n' "$name" >> "$STUB_BUILDS"
      {
        cat "$3"
        php -r x || true
        for shared in lib contracts; do
          [ ! -d "$ROOT/$shared" ] || (cd "$ROOT/$shared" && find . -type f | LC_ALL=C sort | xargs -r cat)
        done
        (cd "$d" && find . -path ./vendor -prune -o -type f -print | LC_ALL=C sort | xargs -r cat)
      } > "$4/$name.phar"
    done
    ;;
esac
STUB
  mkdir -p "$w/src/lib/src" "$w/src/contracts/src"
  printf 'lib one\n' > "$w/src/lib/src/L.php"
  printf 'contracts one\n' > "$w/src/contracts/src/C.php"
  local p
  for p in alpha beta; do
    mkdir -p "$w/src/$p/src"
    printf '{}\n' > "$w/src/$p/composer.json"
    printf 'name: %s\n' "$p" > "$w/src/$p/plugin.yml"
    printf '%s source one\n' "$p" > "$w/src/$p/src/P.php"
  done
  printf 'tool v1\n' > "$w/served/tool-1.phar"
  printf 'tool v2\n' > "$w/served/tool-2.phar"
  W="$w"
  SERVED_SHA_1="$(sha256sum "$w/served/tool-1.phar" | cut -d' ' -f1)"
  SERVED_SHA_2="$(sha256sum "$w/served/tool-2.phar" | cut -d' ' -f1)"
  export STUB_BUILDS="$w/builds"

  # $1 game tree, $2 output folder, $3 cache folder, $4 tool number (1 or 2).
  # The exit status is the build's, and its log is $w/log.
  run_build() {
    local tool="${4:-$TOOL_NO}" sha served status=0
    sha="SERVED_SHA_$tool"
    : > "$STUB_BUILDS"
    served="$W/served/tool-$tool.phar"
    served="$(cygpath -m "$served" 2> /dev/null || printf '%s' "$served")"
    PATH="$W/bin:$PATH" PLUGIN_CACHE_DIR="$3" bash -c '
      . "$1"
      PHARYNX_URL="file:///${2#/}"
      PHARYNX_SHA256="$3"
      build "$4" "$5"
    ' _ "$script" "$served" "${!sha}" "$1" "$2" > "$W/log" 2>&1 || status=$?
    BUILT="$(sort "$STUB_BUILDS" | tr '\n' ' ')"
    return "$status"
  }

  local game="$w/src" cache="$w/cache"
  TOOL_NO=1

  # A build with no cache folder at all is the reference for what a fresh build makes.
  : > "$w/blocker"
  run_build "$game" "$w/fresh" "$w/blocker/none" || true
  check "an unusable cache folder is not an error, and every plugin is built from source" \
    '[ -s "$w/fresh/alpha.phar" ] && [ -s "$w/fresh/beta.phar" ] && [ "$BUILT" = "alpha beta " ] && grep -q "no usable plugin cache" "$w/log"'

  run_build "$game" "$w/cold" "$cache"
  check "a cold cache builds every plugin and keeps it" \
    '[ "$BUILT" = "alpha beta " ] && [ "$(ls "$cache/phars/alpha"/*.phar 2> /dev/null | wc -l)" -eq 1 ] && [ -f "$cache/tool/pharynx-$SERVED_SHA_1.phar" ]'
  check "a built file is the one a fresh build makes" \
    'same "$w/cold/alpha.phar" "$w/fresh/alpha.phar" && same "$w/cold/beta.phar" "$w/fresh/beta.phar"'

  run_build "$game" "$w/warm" "$cache"
  check "an unchanged tree builds nothing and reuses both files" \
    '[ -z "$BUILT" ] && grep -q "2 reused from the cache, 0 built, pharynx kept" "$w/log"'
  check "a reused file is byte-identical to a fresh build" \
    'same "$w/warm/alpha.phar" "$w/fresh/alpha.phar" && same "$w/warm/beta.phar" "$w/fresh/beta.phar"'

  printf 'alpha source two\n' > "$game/alpha/src/P.php"
  run_build "$game" "$w/edit" "$cache"
  check "a changed plugin source rebuilds that plugin and no other" '[ "$BUILT" = "alpha " ]'
  local ref="$w/ref-edit"
  run_build "$game" "$ref" "$w/blocker/none" || true
  check "a partly cached build matches a fresh build of the same tree" \
    'same "$w/edit/alpha.phar" "$ref/alpha.phar" && same "$w/edit/beta.phar" "$ref/beta.phar"'
  check "a changed source is a different file" '! same "$w/edit/alpha.phar" "$w/warm/alpha.phar"'

  printf 'lib two\n' > "$game/lib/src/L.php"
  run_build "$game" "$w/o" "$cache"
  check "a changed lib rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'

  printf 'contracts two\n' > "$game/contracts/src/C.php"
  run_build "$game" "$w/o" "$cache"
  check "a changed contracts folder rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'

  printf 'beta extra\n' > "$game/beta/src/Extra.php"
  run_build "$game" "$w/o" "$cache"
  check "a plugin file that is added rebuilds that plugin" '[ "$BUILT" = "beta " ]'

  TOOL_NO=2
  run_build "$game" "$w/o" "$cache"
  check "a different pharynx pin rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'
  run_build "$game" "$w/o" "$cache"
  check "and the next run under that pin reuses them" '[ -z "$BUILT" ]'

  STUB_PHP=8.3.0 run_build "$game" "$w/o" "$cache"
  check "a different PHP version rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'
  STUB_PHP=8.3.0 STUB_COMPOSER=2.9.0 run_build "$game" "$w/o" "$cache"
  check "a different composer version rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'

  export STUB_PHP=8.3.0 STUB_COMPOSER=2.9.0
  printf '# recipe edit\n' >> "$game/.github/scripts/packages.sh"
  run_build "$game" "$w/o" "$cache"
  check "a changed packages.sh rebuilds every plugin" '[ "$BUILT" = "alpha beta " ]'

  # The previous release's tree shares the cache with the current one.
  cp -a "$game" "$w/prev"
  printf 'beta source old\n' > "$w/prev/beta/src/P.php"
  run_build "$w/prev" "$w/prev-out" "$cache"
  check "a tree that differs in one plugin reuses the other from the same cache" '[ "$BUILT" = "beta " ]'

  # Break one cached file in place, keeping its recorded sum.
  local entry
  for entry in "$cache/phars/alpha"/*.phar; do
    [ -e "$entry" ] || continue
    printf 'tampered\n' > "$entry"
  done
  run_build "$game" "$w/bad" "$cache"
  check "a cached file whose bytes do not match its sum is rebuilt, never used" \
    '[ "$BUILT" = "alpha " ] && ! grep -q tampered "$w/bad/alpha.phar"'
  for entry in "$cache/phars/beta"/*.phar; do rm -f "$entry.sha256"; done
  run_build "$game" "$w/bad" "$cache"
  check "a cached file with no sum is rebuilt" '[ "$BUILT" = "beta " ]'

  # A fingerprint that cannot be computed.
  local before
  before="$(find "$cache/phars" -name '*.phar' 2> /dev/null | wc -l)"
  STUB_PHP_FAIL=1 run_build "$game" "$w/nofp" "$cache"
  check "inputs that cannot be fingerprinted build every plugin from source and keep nothing" \
    '[ "$BUILT" = "alpha beta " ] && [ "$(find "$cache/phars" -name "*.phar" 2> /dev/null | wc -l)" -eq "$before" ] && grep -q "could not be fingerprinted" "$w/log"'

  ln -s missing-target "$game/alpha/src/Dangling.php" 2> /dev/null || true
  if [ -L "$game/alpha/src/Dangling.php" ]; then
    run_build "$game" "$w/dang" "$cache"
    check "one plugin that cannot be fingerprinted is built, and the rest still come from the cache" \
      '[ "$BUILT" = "alpha " ] && grep -q "alpha could not be fingerprinted" "$w/log"'
    rm -f "$game/alpha/src/Dangling.php"
  fi

  # A staged build that fails falls back to the whole tree.
  : > "$game/needs-full-tree"
  printf 'beta source three\n' > "$game/beta/src/P.php"
  STUB_FULL_TREE=1 run_build "$game" "$w/stage" "$cache"
  check "a failed staged build falls back to building every plugin from the whole tree" \
    '[ -s "$w/stage/alpha.phar" ] && [ -s "$w/stage/beta.phar" ] && grep -q "staged build of beta failed" "$w/log"'

  # The pharynx file.
  local fresh_cache="$w/cache2"
  TOOL_NO=1
  run_build "$game" "$w/o" "$fresh_cache"
  printf 'swapped\n' > "$fresh_cache/tool/pharynx-$SERVED_SHA_1.phar"
  run_build "$game" "$w/o" "$fresh_cache"
  check "a kept pharynx that no longer matches the pin is fetched again and checked" \
    'same "$fresh_cache/tool/pharynx-$SERVED_SHA_1.phar" "$w/served/tool-1.phar" && grep -q "does not match its pin" "$w/log"'
  mv "$w/served/tool-1.phar" "$w/served/tool-1.gone"
  run_build "$game" "$w/o" "$fresh_cache" || true
  check "a kept pharynx that matches the pin is used without a fetch" 'grep -q "pharynx kept" "$w/log"'
  mv "$w/served/tool-1.gone" "$w/served/tool-1.phar"

  printf 'not the pinned tool\n' > "$w/served/tool-1.phar"
  local refused=0
  run_build "$game" "$w/refused" "$w/cache3" || refused=1
  check "a fetched pharynx that misses the pin is refused and nothing is built" \
    '[ "$refused" -eq 1 ] && [ -z "$BUILT" ] && [ ! -e "$w/refused/alpha.phar" ] && grep -q "does not match the pinned sha256" "$w/log"'
  check "a refused pharynx is not kept" '[ ! -e "$w/cache3/tool/pharynx-$SERVED_SHA_1.phar" ]'
  printf 'tool v1\n' > "$w/served/tool-1.phar"

  # Bounded growth.
  local pc="$w/cache4" i f
  for i in 1 2 3 4 5; do
    printf 'beta revision %s\n' "$i" > "$game/beta/src/P.php"
    for f in "$pc/phars/beta"/*.phar; do
      [ -e "$f" ] || continue
      touch -d "@$(($(stat -c %Y "$f") - 100))" "$f"
    done
    PLUGIN_CACHE_KEEP=3 run_build "$game" "$w/o" "$pc"
  done
  check "only the newest PLUGIN_CACHE_KEEP files of a plugin stay, with their sums" \
    '[ "$(ls "$pc/phars/beta"/*.phar 2> /dev/null | wc -l)" -eq 3 ] && [ "$(ls "$pc/phars/beta"/*.sha256 2> /dev/null | wc -l)" -eq 3 ] && same "$w/o/beta.phar" "$(ls -t "$pc/phars/beta"/*.phar 2> /dev/null | head -n 1)"'
  check "the unchanged plugin kept one file" '[ "$(ls "$pc/phars/alpha"/*.phar 2> /dev/null | wc -l)" -eq 1 ]'

  check "the script refuses an unknown subcommand" '! bash "$script" nothing > /dev/null 2>&1'
}

if [ "${1:-}" = "--suite-only" ]; then
  suite "$2"
  exit "$FAILS"
fi

suite "$REAL"
if [ "$FAILS" -eq 0 ]; then pass "the suite passes against plugin-cache.sh"; else fail "the suite fails against plugin-cache.sh"; fi

# $1 what is broken, then one sed program per change to the script.
mutant() {
  local label="$1" copy outcome outer="$FAILS" prog
  local -a args=()
  shift
  for prog in "$@"; do args+=(-e "$prog"); done
  copy="$TOP/mutant.sh"
  sed "${args[@]}" "$REAL" > "$copy"
  if same "$copy" "$REAL"; then
    FAILS=$((outer + 1))
    printf 'FAIL mutant not made: %s\n' "$label"
    return
  fi
  QUIET=1
  suite "$copy"
  outcome="$FAILS"
  QUIET=0
  FAILS="$outer"
  if [ "$outcome" -gt 0 ]; then pass "the suite goes red when $label ($outcome checks fail)"; else fail "the suite stayed green when $label"; fi
}

mutant "the fingerprint ignores the plugin's own tree" 's/^key_plugin() {.*/key_plugin() { echo fixed; }/'
mutant "the fingerprint ignores lib" 's/^SHARED_PACKAGES=(lib contracts)/SHARED_PACKAGES=(contracts)/'
mutant "the fingerprint ignores contracts" 's/^SHARED_PACKAGES=(lib contracts)/SHARED_PACKAGES=(lib)/'
mutant "the fingerprint ignores the pharynx pin" 's/^key_tool() {.*/key_tool() { echo fixed; }/'
mutant "the fingerprint ignores the PHP version" 's/^key_php() {$/key_php() { echo fixed; return 0/'
mutant "the fingerprint ignores the composer version" 's/^key_composer() {$/key_composer() { echo fixed; return 0/'
mutant "the fingerprint ignores packages.sh" 's/^key_recipe() {$/key_recipe() { echo fixed; return 0/'
mutant "a cached file is used without checking its sum" 's/^cache_valid() {$/cache_valid() { [ -s "$1" ]; return/' '/{ rm -f "\$3"; return 1; }/d'
mutant "a fetched pharynx is not checked against the pin" 's/^pin_ok() {.*/pin_ok() { return 0; }/'
mutant "the cache is never read" 's/^cache_copy() {$/cache_copy() { return 1/'
mutant "the cache is never pruned" 's/^cache_prune() {$/cache_prune() { return 0/'
mutant "the cache is never written" 's/^cache_store() {$/cache_store() { return 0/'

pin_sha="$(sed -n 's/^PHARYNX_SHA256=//p' "$REAL")"
check "the pharynx pin is one sha256 and the url names the pinned version" \
  '[[ "$pin_sha" =~ ^[0-9a-f]{64}$ ]] && grep -q "^PHARYNX_URL=\".*/download/\$PHARYNX_VERSION/pharynx.phar\"" "$REAL"'

# The workflow builds both trees through the script and fetches nothing itself.
step="$(sed -n "/name: Build every plugin's phar with pharynx/,/name: Rebuild the levels/p" "$WORKFLOW")"
check "the workflow builds the release tree and the previous tree through the script" \
  'grep -q "bash deploy/plugin-cache.sh build \"\$GAME_DIR\" \"\$PHARS_DIR\"" <<< "$step" && grep -q "bash deploy/plugin-cache.sh build \"\$PREV_GAME_DIR\" \"\$PREV_PHARS_DIR\"" <<< "$step"'
check "the workflow step fetches no pharynx and runs no packages.sh phar of its own" '! grep -q "curl\|packages.sh" <<< "$step"'

if [ "$FAILS" -ne 0 ]; then
  printf '%s check(s) failed\n' "$FAILS"
  exit 1
fi
printf 'all plugin-cache checks passed\n'

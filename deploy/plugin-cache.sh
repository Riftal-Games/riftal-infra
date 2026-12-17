#!/usr/bin/env bash
# Builds every riftal-game plugin's phar for a release, reusing the phar a
# runner already built from the same inputs.
#
#   plugin-cache.sh build <riftal-game tree> <output folder>
#
# The output is what riftal-game's .github/scripts/packages.sh phar writes, one
# <folder>.phar per plugin. A plugin's fingerprint is a hash of its own tree, of
# lib and contracts (the only path packages a plugin requires), of packages.sh,
# of the pharynx pin, and of the PHP and composer versions that run the build.
# Any change to one of them is a new fingerprint and a fresh build.
#
# The cache is a folder on the runner outside the checkout:
#   PLUGIN_CACHE_DIR, else $RUNNER_TOOL_CACHE/riftal-release, else
#   $HOME/.cache/riftal-release.
# It holds pharynx, kept under the sha256 pinned below, and each built phar with
# the sha256 of its bytes. A phar whose bytes do not match its recorded hash is
# never used. An unusable cache folder, a fingerprint that cannot be computed
# and a staged build that fails each end in the build packages.sh does alone,
# every plugin from source. Only a pharynx whose bytes miss the pin, or a build
# that fails on its own, fails the run.
#
# PLUGIN_CACHE_KEEP is how many fingerprints per plugin stay, newest first.
set -euo pipefail

PHARYNX_VERSION=0.3.8
PHARYNX_URL="https://github.com/SOF3/pharynx/releases/download/$PHARYNX_VERSION/pharynx.phar"
PHARYNX_SHA256=de84964df51d595a9d521ee42df010cf6e817b1e5ceef17de6ef884c41b28133

# lib and contracts are the Composer path repositories every plugin names.
SHARED_PACKAGES=(lib contracts)

DEFAULT_KEEP=6
STALE_PLUGIN_DAYS=60

warn() { printf '::warning::%s\n' "$*"; }

sha_of() { sha256sum "$1" | cut -d' ' -f1; }

# Mode, path and link target of every file, then the hash of every file's
# content, so a rename, a mode change and an edit each change the key. vendor/
# and .git at the top are build output and history, not source.
tree_key() {
  local dir="$1" listing contents
  [ -d "$dir" ] || return 1
  listing="$(cd "$dir" && find . -path ./vendor -prune -o -path ./.git -prune -o \
    \( -type f -o -type l \) -printf '%m %p %l\n' | LC_ALL=C sort)" || return 1
  contents="$(cd "$dir" && find . -path ./vendor -prune -o -path ./.git -prune -o \
    \( -type f -o -type l \) -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)" || return 1
  printf '%s\n%s\n' "$listing" "$contents" | sha256sum | cut -d' ' -f1
}

key_tool() { printf 'pharynx %s\n' "$PHARYNX_SHA256"; }

key_php() {
  local v
  v="$(php -r 'echo PHP_VERSION, " ", PHP_OS_FAMILY;')" || return 1
  [ -n "$v" ] || return 1
  printf 'php %s\n' "$v"
}

key_composer() {
  local v
  v="$(composer --version 2> /dev/null | head -n 1)" || return 1
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

key_recipe() {
  local script="$1/.github/scripts/packages.sh"
  [ -f "$script" ] || return 1
  printf 'packages.sh %s\n' "$(sha_of "$script")"
}

key_shared() {
  local game="$1" shared key out=""
  for shared in "${SHARED_PACKAGES[@]}"; do
    if [ -d "$game/$shared" ]; then
      key="$(tree_key "$game/$shared")" || return 1
      out+="$shared $key"$'\n'
    else
      out+="$shared absent"$'\n'
    fi
  done
  printf '%s' "$out"
}

key_plugin() { tree_key "$1/$2"; }

# Everything about a build that is not one plugin's own tree.
env_key() {
  local game="$1" tool php composer recipe shared
  tool="$(key_tool)" || return 1
  php="$(key_php)" || return 1
  composer="$(key_composer)" || return 1
  recipe="$(key_recipe "$game")" || return 1
  shared="$(key_shared "$game")" || return 1
  printf '%s\n%s\n%s\n%s\n%s\n' "$tool" "$php" "$composer" "$recipe" "$shared" | sha256sum | cut -d' ' -f1
}

plugin_fp() {
  local envk="$1" game="$2" name="$3" key
  key="$(key_plugin "$game" "$name")" || return 1
  printf '%s\n%s\n%s\n' "$envk" "$name" "$key" | sha256sum | cut -d' ' -f1
}

cache_root() {
  local root
  if [ -n "${PLUGIN_CACHE_DIR:-}" ]; then
    root="$PLUGIN_CACHE_DIR"
  elif [ -n "${RUNNER_TOOL_CACHE:-}" ]; then
    root="$RUNNER_TOOL_CACHE/riftal-release"
  elif [ -n "${HOME:-}" ]; then
    root="$HOME/.cache/riftal-release"
  else
    return 1
  fi
  mkdir -p "$root/phars" "$root/tool" 2> /dev/null || return 1
  [ -d "$root/phars" ] && [ -w "$root/phars" ] && [ -d "$root/tool" ] && [ -w "$root/tool" ] || return 1
  printf '%s\n' "$root"
}

pin_ok() { [ "$(sha_of "$1")" = "$PHARYNX_SHA256" ]; }

# Sets PHARYNX and TOOL_SOURCE. A kept copy is used only while it still hashes to
# the pin, and a fetch is used only if it does.
ensure_tool() {
  local kept="" fetched="$WORK/pharynx.phar"
  TOOL_SOURCE=fetched
  if [ -n "$CACHE" ]; then
    kept="$CACHE/tool/pharynx-$PHARYNX_SHA256.phar"
    if [ -f "$kept" ]; then
      if pin_ok "$kept"; then
        PHARYNX="$kept"
        TOOL_SOURCE=kept
        return 0
      fi
      warn "the kept pharynx does not match its pin, so it is fetched again"
      rm -f "$kept"
    fi
  fi
  curl -fsSLo "$fetched" "$PHARYNX_URL" \
    || { printf '::error::pharynx %s could not be fetched\n' "$PHARYNX_VERSION"; return 1; }
  pin_ok "$fetched" \
    || { printf '::error::the pharynx fetched from %s does not match the pinned sha256 %s, so it is refused\n' "$PHARYNX_URL" "$PHARYNX_SHA256"; return 1; }
  PHARYNX="$fetched"
  if [ -n "$kept" ]; then
    if cp "$fetched" "$kept.tmp.$$" && mv -f "$kept.tmp.$$" "$kept"; then
      PHARYNX="$kept"
    else
      rm -f "$kept.tmp.$$"
      warn "pharynx could not be kept in the cache, so the next run fetches it again"
    fi
  fi
}

entry_path() { printf '%s/phars/%s/%s.phar' "$CACHE" "$1" "$2"; }

# $1 a cached phar. Its bytes must hash to the sum written beside it.
cache_valid() {
  local phar="$1" want got
  [ -s "$phar" ] && [ -f "$phar.sha256" ] || return 1
  want="$(cat "$phar.sha256")" || return 1
  got="$(sha_of "$phar")" || return 1
  [ -n "$want" ] && [ "$want" = "$got" ]
}

# $1 plugin folder, $2 fingerprint, $3 destination. Copies only a valid entry,
# then checks the copy.
cache_copy() {
  local src want
  src="$(entry_path "$1" "$2")"
  cache_valid "$src" || return 1
  want="$(cat "$src.sha256")"
  cp "$src" "$3" || return 1
  [ "$(sha_of "$3")" = "$want" ] || { rm -f "$3"; return 1; }
  touch "$src" "$(dirname "$src")" 2> /dev/null || true
}

# $1 plugin folder, $2 fingerprint, $3 the built phar. The phar lands before its
# sum, and a reader needs both.
cache_store() {
  local dir="$CACHE/phars/$1" tmp
  mkdir -p "$dir" || return 1
  tmp="$dir/.tmp.$$.$2"
  if ! { cp "$3" "$tmp.phar" && sha_of "$tmp.phar" > "$tmp.sha256" \
    && mv -f "$tmp.phar" "$dir/$2.phar" && mv -f "$tmp.sha256" "$dir/$2.phar.sha256"; }; then
    rm -f "$tmp.phar" "$tmp.sha256"
    return 1
  fi
}

cache_prune() {
  local dir="$CACHE/phars/$1" keep="${PLUGIN_CACHE_KEEP:-$DEFAULT_KEEP}" n=0 f
  [[ "$keep" =~ ^[1-9][0-9]*$ ]] || keep="$DEFAULT_KEEP"
  [ -d "$dir" ] || return 0
  find "$dir" -maxdepth 1 -name '.tmp.*' -mmin +1440 -exec rm -f {} + 2> /dev/null || true
  while IFS= read -r f; do
    n=$((n + 1))
    if [ "$n" -gt "$keep" ]; then
      rm -f "$f" "$f.sha256"
    fi
  done < <(ls -1t "$dir"/*.phar 2> /dev/null || true)
}

cache_prune_stale() {
  find "$CACHE/phars" -mindepth 1 -maxdepth 1 -type d -mtime +"$STALE_PLUGIN_DAYS" -exec rm -rf {} + 2> /dev/null || true
}

packages() { bash "$GAME/.github/scripts/packages.sh" "$@"; }

# The plugin folders go to a throwaway root with lib and contracts beside them,
# so packages.sh builds only those.
staged_build() {
  local stage="$WORK/stage" shared name
  rm -rf "$stage" "$WORK/stage-out"
  mkdir -p "$stage" || return 1
  for shared in "${SHARED_PACKAGES[@]}"; do
    [ ! -d "$GAME/$shared" ] || cp -a "$GAME/$shared" "$stage/$shared" || return 1
  done
  for name in "$@"; do
    cp -a "$GAME/$name" "$stage/$name" || return 1
  done
  packages phar "$stage" "$PHARYNX" "$WORK/stage-out" || return 1
  for name in "$@"; do
    [ -s "$WORK/stage-out/$name.phar" ] || return 1
    cp "$WORK/stage-out/$name.phar" "$OUT/$name.phar" || return 1
  done
}

build() {
  local game="${1:?usage: plugin-cache.sh build <riftal-game tree> <output folder>}"
  local out="${2:?usage: plugin-cache.sh build <riftal-game tree> <output folder>}"
  local started=$SECONDS listing path name envk="" fp
  local -a names=() miss=()
  local -A fps=()
  local hits=0

  GAME="$(cd "$game" && pwd)"
  mkdir -p "$out"
  OUT="$(cd "$out" && pwd)"
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT

  CACHE=""
  CACHE="$(cache_root)" || { CACHE=""; warn "no usable plugin cache folder, so every plugin is built from source"; }
  ensure_tool

  listing="$(packages list-plugins "$GAME")" || { printf '::error::packages.sh could not list the plugins\n'; return 1; }
  while IFS= read -r path; do
    [ -z "$path" ] || names+=("$(basename "$path")")
  done <<< "$listing"

  if [ -n "$CACHE" ]; then
    envk="$(env_key "$GAME")" || { warn "the build inputs could not be fingerprinted, so every plugin is built from source"; envk=""; }
  fi
  for name in "${names[@]}"; do
    fp=""
    if [ -n "$envk" ]; then
      fp="$(plugin_fp "$envk" "$GAME" "$name")" \
        || { warn "$name could not be fingerprinted, so it is built from source"; fp=""; }
    fi
    fps[$name]="$fp"
    if [ -n "$fp" ] && cache_copy "$name" "$fp" "$OUT/$name.phar"; then
      hits=$((hits + 1))
    else
      miss+=("$name")
    fi
  done

  if [ "${#miss[@]}" -gt 0 ]; then
    if [ "${#miss[@]}" -eq "${#names[@]}" ]; then
      packages phar "$GAME" "$PHARYNX" "$OUT"
    elif ! (staged_build "${miss[@]}"); then
      warn "the staged build of ${miss[*]} failed, so every plugin is built from source"
      packages phar "$GAME" "$PHARYNX" "$OUT"
    fi
    for name in "${miss[@]}"; do
      [ -s "$OUT/$name.phar" ] || { printf '::error::%s has no phar in %s after its build\n' "$name" "$OUT"; return 1; }
      if [ -n "${fps[$name]}" ] && ! cache_store "$name" "${fps[$name]}" "$OUT/$name.phar"; then
        warn "$name's phar could not be kept in the cache"
      fi
    done
  fi

  if [ -n "$CACHE" ]; then
    for name in "${names[@]}"; do
      cache_prune "$name"
    done
    cache_prune_stale
  fi
  printf 'plugin files: %s reused from the cache, %s built, pharynx %s, %s s\n' \
    "$hits" "${#miss[@]}" "$TOOL_SOURCE" "$((SECONDS - started))"
}

main() {
  case "${1:-}" in
    build) shift; build "$@" ;;
    *) printf 'usage: plugin-cache.sh build <riftal-game tree> <output folder>\n' >&2; exit 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi

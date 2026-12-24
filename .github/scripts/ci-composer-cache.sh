#!/usr/bin/env bash
# Usage: ci-composer-cache.sh [--no-dev]
#
# Gives the rest of the job composer.phar and the feedback worker's packages
# from the copies this runner keeps (fetch-pinned.sh), so only this step can
# fail on a download of them. --no-dev leaves out what only the worker's tests
# need. composer.lock holds no checksum for an archive GitHub makes, so
# .github/composer-dists.sha256 holds one for each address in the lock.
#
# release-image.sh has to stay as a release runs it, so two shims go first on
# PATH: curl answers the composer.phar address with the checked file, and docker
# gives a container that runs `composer.phar install` the packages and no
# network. images/feedback-worker/selftest.sh reads RIFTAL_COMPOSER_CACHE.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${CI_COMPOSER_ROOT:-$here/../..}"
sums="$root/.github/composer-dists.sha256"
dir="${RUNNER_TEMP:?}/riftal-composer"
sections='.packages[], ."packages-dev"[]'
[ "${1:-}" != --no-dev ] || sections='.packages[]'

# A second run in one job must not find its own shims below.
rm -rf "$dir"
mkdir -p "$dir/bin" "$dir/cache/files"
real_curl="$(command -v curl)"
real_docker="$(command -v docker)"

version="$(sed -n 's/^COMPOSER_VERSION=//p' "$root/deploy/release-image.sh")"
phar_url="https://getcomposer.org/download/$version/composer.phar"
printf '%s\n%s\n%s\n' "$phar_url" "$(sed -n 's/^COMPOSER_SHA256=//p' "$root/deploy/release-image.sh")" \
  "$dir/composer.phar" >"$dir/list"

# Composer looks a package up under its name and the SHA-1 of its address.
packages="$(jq -r "$sections | [.name, .dist.type, .dist.url] | @tsv" <"$root/images/feedback-worker/composer.lock" | tr -d '\r')"
while IFS=$'\t' read -r name type url; do
  sum="$(awk -v url="$url" '$2 == url { print $1 }' "$sums")"
  if [ -z "$sum" ]; then
    printf '::error::.github/composer-dists.sha256 has no "<sha256>  <address>" line for %s, which composer.lock names: %s\n' "$name" "$url"
    exit 1
  fi
  printf '%s\n%s\n%s\n' "$url" "$sum" "$dir/cache/files/$name/$(printf '%s' "$url" | sha1sum | cut -d' ' -f1).$type" >>"$dir/list"
done <<<"$packages"

# Three at once, as release-image.sh and the worker's self-test limit Composer.
# One that fails does not stop the others, so the next run finds them kept.
if ! xargs -d '\n' -P 3 -n 3 bash "$here/fetch-pinned.sh" <"$dir/list"; then
  printf '::error::not every Composer download succeeded, the lines above name each one that failed\n'
  exit 1
fi

cat >"$dir/bin/curl" <<EOF
#!/bin/sh
real='$real_curl' url='$phar_url' phar='$dir/composer.phar'
EOF
cat >>"$dir/bin/curl" <<'EOF'
out='' last=''
for arg in "$@"; do
  case "$last" in -*o) out="$arg" ;; esac
  last="$arg"
done
if [ "$last" = "$url" ] && [ -n "$out" ]; then
  exec cp "$phar" "$out"
fi
exec "$real" "$@"
EOF
cat >"$dir/bin/docker" <<EOF
#!/bin/sh
real='$real_docker' cache='$dir/cache'
EOF
cat >>"$dir/bin/docker" <<'EOF'
if [ "${1:-}" = run ]; then
  for arg in "$@"; do
    case "$arg" in
      *'composer.phar install'*)
        shift
        exec "$real" run --network none -v "$cache:/riftal-composer:ro" \
          -e COMPOSER_CACHE_DIR=/riftal-composer -e COMPOSER_CACHE_READ_ONLY=1 "$@"
        ;;
    esac
  done
fi
exec "$real" "$@"
EOF
chmod 0755 "$dir/bin/curl" "$dir/bin/docker"

printf '%s\n' "$dir/bin" >>"${GITHUB_PATH:?}"
printf 'RIFTAL_COMPOSER_CACHE=%s\n' "$dir/cache" >>"${GITHUB_ENV:?}"
printf 'composer %s and %s packages are ready in %s\n' "$version" "$(find "$dir/cache" -type f | wc -l)" "$dir"

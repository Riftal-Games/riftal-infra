#!/usr/bin/env bash
# Self-test for fetch-pinned.sh and ci-composer-cache.sh. A fake curl plays one
# word of $FAKE/plan a call and a fake docker prints its arguments, so nothing
# here reaches a network or a daemon.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
passes=0
failures=0
expected=23
# $1 what must hold, then a command.
check() {
  local name="$1"
  shift
  if "$@"; then
    printf '  ok    %s\n' "$name"
    passes=$((passes + 1))
  else
    printf '::error::%s\n%s\n' "$name" "${out:-}"
    failures=$((failures + 1))
  fi
}
says() { grep -qF -- "$1" <<<"$out"; }
fails() { [ "$status" -ne 0 ]; }
calls() { [ "$(wc -l <"$FAKE/calls")" -eq "$1" ]; }

export FAKE="$work/fake" RUNNER_TOOL_CACHE="$work/tools" FETCH_RETRY_STEP=0
mkdir -p "$FAKE" "$work/bin"
cat >"$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
out='' last=''
for arg in "$@"; do
  [ "$last" != -o ] || out="$arg"
  last="$arg"
done
printf '%s\n' "$*" >>"$FAKE/calls"
word="$(sed -n "$(wc -l <"$FAKE/calls")p" "$FAKE/plan" 2>/dev/null)"
[[ " $* " == *' -C - '* ]] || rm -f "$out"
held="$(cat "$out" 2>/dev/null | wc -c)"
body="$FAKE/body"
[ ! -f "$FAKE/${last##*/}" ] || body="$FAKE/${last##*/}"
case "${word:-whole}" in
  # A server that can continue a file sends what comes after the bytes held.
  whole) tail -c "+$((held + 1))" "$body" >>"$out" ;;
  cut) head -c 5 "$body" >"$out"; exit 18 ;;
  wrong) printf 'something else' >"$out" ;;
  norange) [ "$held" -eq 0 ] || exit 33; cp "$body" "$out" ;;
  beyond) printf 416; exit 22 ;;
  down) exit 28 ;;
esac
EOF
printf '#!/bin/sh\nprintf "[%%s]" "$@"\n' >"$work/bin/docker"
chmod 0755 "$work/bin/curl" "$work/bin/docker"
export PATH="$work/bin:$PATH"

printf 'the pinned file\n' >"$FAKE/body"
sha="$(sha256sum "$FAKE/body" | cut -d' ' -f1)"
url=https://example.invalid/tool
kept="$RUNNER_TOOL_CACHE/riftal-downloads/$(printf '%s' "$url" | sha256sum | cut -d' ' -f1)-$sha"
# $@ the plan. Fetches to $work/got, which starts missing.
fetch() {
  printf '%s\n' "$@" >"$FAKE/plan"
  : >"$FAKE/calls"
  rm -f "$work/got"
  out="$(bash "$here/fetch-pinned.sh" "$url" "$sha" "$work/got" 2>&1)"
  status=$?
}
# $1 the calls to curl it may take.
got() {
  [ "$status" -eq 0 ] && cmp -s "$FAKE/body" "$work/got" && cmp -s "$FAKE/body" "$kept" && [ ! -e "$kept.part" ] && calls "$1"
}
nothing_kept() { fails && [ ! -e "$kept" ] && [ ! -e "$work/got" ]; }

printf '== fetch-pinned.sh\n'
fetch wrong
check "a wrong download fails" nothing_kept
check "a wrong download is named" says "the download of $url does not have the SHA-256"
fetch down down down down down
check "a download that keeps failing fails after five tries" calls 5
check "it is named as a download" says "::error::download failed: $url"
fetch cut cut cut cut cut
check "a download that is cut off every time leaves nothing a later run trusts" nothing_kept
check "the part that arrived stays for the next run" test "$(wc -c <"$kept.part")" -eq 5
fetch whole
check "the next run goes on from the part that is there" got 1
fetch whole
check "a kept file is used without the network" got 0
url="$url-2.0" fetch whole
check "a file kept under one address is downloaded for another" calls 1
printf 'x' >>"$kept"
fetch whole
check "a damaged kept file is fetched again" got 1
check "a damaged kept file is reported" says 'is damaged and is fetched again'
rm "$kept"
printf 'bad bytes' >"$kept.part"
fetch whole whole
check "a damaged part is thrown away and the file fetched whole" got 2
rm "$kept"
printf 'the p' >"$kept.part"
fetch norange norange
check "a server that cannot continue a file sends it whole" got 2
rm "$kept"
printf 'more bytes than the file has' >"$kept.part"
fetch beyond norange
check "a part that is longer than the file is thrown away" got 2

printf '== ci-composer-cache.sh\n'
fixture="$work/checkout"
mkdir -p "$fixture/deploy" "$fixture/.github" "$fixture/images/feedback-worker"
for name in composer.phar one two; do printf '%s\n' "$name" >"$FAKE/$name"; done
sum() { sha256sum "$FAKE/$1" | cut -d' ' -f1; }
printf 'COMPOSER_VERSION=1.2.3\nCOMPOSER_SHA256=%s\n' "$(sum composer.phar)" >"$fixture/deploy/release-image.sh"
printf '{"packages":[{"name":"a/one","dist":{"type":"zip","url":"https://example.invalid/one"}}],
  "packages-dev":[{"name":"b/two","dist":{"type":"zip","url":"https://example.invalid/two"}}]}' >"$fixture/images/feedback-worker/composer.lock"
printf '%s  https://example.invalid/one\n' "$(sum one)" >"$fixture/.github/composer-dists.sha256"
composer_cache() {
  : >"$FAKE/plan"
  : >"$FAKE/calls"
  out="$(CI_COMPOSER_ROOT="$fixture" RUNNER_TEMP="$work/temp" GITHUB_PATH="$work/path" GITHUB_ENV="$work/env" \
    bash "$here/ci-composer-cache.sh" "$@" 2>&1)"
  status=$?
}
composer_cache
check "a locked package without a SHA-256 fails" fails
check "that package is named" says 'line for b/two, which composer.lock names: https://example.invalid/two'
printf '%s  https://example.invalid/two\n' "$(printf 'three' | sha256sum | cut -d' ' -f1)" >>"$fixture/.github/composer-dists.sha256"
composer_cache
check "a package that does not match its SHA-256 fails the step by name" says 'the download of https://example.invalid/two does not have'
composer_cache --no-dev
tree="$work/temp/riftal-composer"
one="$tree/cache/files/a/one/$(printf 'https://example.invalid/one' | sha1sum | cut -d' ' -f1).zip"
check "a package lies where Composer looks for it" cmp -s "$FAKE/one" "$one"

shims="$(cat "$work/path")"
phar=https://getcomposer.org/download/1.2.3/composer.phar
: >"$FAKE/calls"
"$shims/curl" -fsSL --retry 3 -o "$work/phar" "$phar"
served() { cmp -s "$FAKE/composer.phar" "$work/phar" && calls 0; }
check "the composer.phar address is answered from the kept copy" served
"$shims/curl" -fsSL -o "$work/other" "$url"
check "another address goes to curl" calls 1
out="$("$shims/docker" run --rm image -c 'php composer.phar install --no-dev')"
check "a Composer install gets the packages read-only and no network" \
  says "[run][--network][none][-v][$tree/cache:/riftal-composer:ro][-e][COMPOSER_CACHE_DIR=/riftal-composer][-e][COMPOSER_CACHE_READ_ONLY=1][--rm][image]"
out="$("$shims/docker" run --rm image php -v)"
check "another container goes through unchanged" test "$out" = '[run][--rm][image][php][-v]'

locked="$(jq -r '.packages[], ."packages-dev"[] | .dist.url' <"$root/images/feedback-worker/composer.lock" | tr -d '\r' | LC_ALL=C sort)"
listed="$(sed -nE 's/^[0-9a-f]{64}  //p' "$root/.github/composer-dists.sha256" | LC_ALL=C sort)"
out="$(diff <(printf '%s\n' "$locked") <(printf '%s\n' "$listed"))"
check "the committed SHA-256 list names the packages of the committed composer.lock and no other" \
  test -n "$locked" -a "$locked" = "$listed"

if [ "$failures" -ne 0 ] || [ "$passes" -ne "$expected" ]; then
  printf '::error::%s of %s checks passed\n' "$passes" "$expected"
  exit 1
fi
printf 'all %s checks passed\n' "$passes"

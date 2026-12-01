#!/usr/bin/env bash
# Self-test for image_config_digest in release-image.sh (riftal-infra#1342). A
# fake docker writes the two layouts a save takes, a classic one whose config is
# <hex>.json and a containerd one whose config is blobs/sha256/<hex>, and the
# digest must be the sha256 of that config blob in both, never the id the fake
# inspect reports. A save listing two images, one with no manifest.json and one
# whose config blob is missing are refused. Starts no container and needs no
# daemon.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/release-image.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
FAILURES=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

config='{"architecture":"amd64","config":{"Labels":{"k":"v"}}}'
want="$(printf '%s' "$config" | sha256sum | cut -d' ' -f1)"
manifest_id="sha256:$(printf '9%.0s' {1..64})"

# $1 the layout name, $2 the config path inside the save, $3 the manifest.json body.
# Leaves the tar the fake docker will save at $work/save.tar.
make_save() {
  local root="$work/root-$1"
  rm -rf "$root"
  mkdir -p "$root/$(dirname "$2")"
  if [ "$2" != MISSING ]; then
    printf '%s' "$config" >"$root/$2"
  fi
  if [ "$3" != NONE ]; then
    printf '%s' "$3" >"$root/manifest.json"
  fi
  [ -n "$(ls -A "$root")" ] || printf 'x' >"$root/other"
  (cd "$root" && tar -cf "$work/save.tar" *)
}

docker() {
  case "$1 $2" in
    'image save') cp "$work/save.tar" "$4" ;;
    'image inspect') printf '%s\n' "$manifest_id" ;;
    *) return 3 ;;
  esac
}

make_save classic "$want.json" "[{\"Config\":\"$want.json\",\"RepoTags\":[\"a:b\"],\"Layers\":[]}]"
if [ "$(image_config_digest a:b)" = "sha256:$want" ]; then
  pass "a classic save yields the config blob's sha256"
else
  fail "a classic save did not yield the config blob's sha256"
fi

make_save containerd "blobs/sha256/$want" "[{\"Config\":\"blobs/sha256/$want\",\"RepoTags\":[\"a:b\"],\"Layers\":[]}]"
got="$(image_config_digest a:b)"
if [ "$got" = "sha256:$want" ] && [ "$got" != "$manifest_id" ]; then
  pass "a containerd save yields the config digest, not the manifest id the daemon reports"
else
  fail "a containerd save yielded $got"
fi

make_save two "blobs/sha256/$want" "[{\"Config\":\"blobs/sha256/$want\"},{\"Config\":\"blobs/sha256/$want\"}]"
if out="$(image_config_digest a:b 2>&1)"; then
  fail "a save listing two images was accepted: $out"
else
  pass "a save listing two images is refused"
fi

make_save nomanifest "blobs/sha256/$want" NONE
if out="$(image_config_digest a:b 2>&1)"; then
  fail "a save with no manifest.json was accepted: $out"
else
  pass "a save with no manifest.json is refused"
fi

make_save noblob MISSING "[{\"Config\":\"blobs/sha256/$want\"}]"
if out="$(image_config_digest a:b 2>&1)"; then
  fail "a save whose config blob is missing was accepted: $out"
else
  pass "a save whose config blob is missing is refused"
fi

if [ "$FAILURES" -ne 0 ]; then
  printf '%d failed\n' "$FAILURES"
  exit 1
fi

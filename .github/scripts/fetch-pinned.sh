#!/usr/bin/env bash
# Usage: fetch-pinned.sh <url> <sha256> <file>
#
# Puts the file with that SHA-256 at <file>, from the copy this runner keeps
# between runs or else from <url>. The kept copy is checked on every use, and
# moved into place in one step after its first check. Its name holds the address
# as well as the SHA-256: a new version pinned with the old SHA-256 has to fail
# here, as it would where nothing is kept. A download that was cut off stays
# beside it as a .part file, and the next try or the next run goes on from
# there: on a slow line one run may not be long enough for the file.
set -euo pipefail

url="${1:?usage: fetch-pinned.sh <url> <sha256> <file>}"
sha="${2:?usage: fetch-pinned.sh <url> <sha256> <file>}"
file="${3:?usage: fetch-pinned.sh <url> <sha256> <file>}"
store="${RUNNER_TOOL_CACHE:?RUNNER_TOOL_CACHE must name the folder this runner keeps}/riftal-downloads"
kept="$store/$(printf '%s' "$url" | sha256sum | cut -d' ' -f1)-$sha"
part="$kept.part"

# Checks the copy at <file>, the one the caller goes on to use.
place() {
  cp "$1" "$file"
  printf '%s  %s\n' "$sha" "$file" | sha256sum -c - 2>/dev/null && return 0
  rm -f "$file"
  return 1
}

mkdir -p "$store" "$(dirname "$file")"
if [ -f "$kept" ]; then
  if place "$kept"; then
    printf 'kept on this runner: %s\n' "$url"
    exit 0
  fi
  printf 'the kept copy of %s is damaged and is fetched again\n' "$url"
  rm -f "$kept"
fi

for try in 1 2 3 4 5; do
  resumed=
  [ ! -s "$part" ] || resumed=1
  status=0
  # A slow transfer may go on, and one that stands still for a minute ends.
  code="$(curl -fsSL --connect-timeout 20 --speed-limit 1 --speed-time 60 -C - -w '%{http_code}' -o "$part" "$url")" || status=$?
  if [ "$status" -eq 0 ]; then
    if place "$part"; then
      mv "$part" "$kept"
      printf 'downloaded: %s\n' "$url"
      exit 0
    fi
    rm -f "$part"
    if [ -z "$resumed" ]; then
      printf '::error::the download of %s does not have the SHA-256 %s\n' "$url" "$sha"
      exit 1
    fi
  elif [ "$status" -eq 33 ] || [ "$code" = 416 ]; then
    # The server cannot go on from where the part ends, so the next try starts
    # at the first byte.
    rm -f "$part"
  fi
  printf 'try %s of 5 to download %s ended with curl exit %s, HTTP %s\n' "$try" "$url" "$status" "${code:-none}"
  sleep "$((try * ${FETCH_RETRY_STEP:-3}))"
done
printf '::error::download failed: %s\n' "$url"
exit 1

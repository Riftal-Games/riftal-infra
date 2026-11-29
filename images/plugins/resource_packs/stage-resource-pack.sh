#!/bin/bash
# Stages the instance's resource packs into its data folder:
#
#   stage-resource-pack.sh <resource_packs directory of the data folder>
#
# resource_packs.yml and the packs its resource_stack names come from the
# directory this script sits in and go to the given one on every boot. Every
# pack is checked against its own <pack>.sha256 first, and any difference stops
# the boot before anything is written, so a client is never sent a pack that is
# not the one committed. Files are installed, not copied over, because the
# source files are read-only in the release image and a copy of a read-only
# file would not be writable on the next boot.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${1:?usage: stage-resource-pack.sh <resource_packs directory of the data folder>}"

refuse() {
	echo "stage-resource-pack.sh: $1" >&2
	exit 1
}

require() {
	[ -s "$here/$1" ] || refuse "$here/$1 is missing or empty"
}

require resource_packs.yml
mapfile -t packs < <(sed -n 's/^  - //p' "$here/resource_packs.yml")
[ "${#packs[@]}" -gt 0 ] || refuse "$here/resource_packs.yml names no pack"

for pack in "${packs[@]}"; do
	require "$pack"
	require "$pack.sha256"
	# The line must name this pack, or sha256sum would check some other file.
	if ! grep -qx "[0-9a-f]\{64\}  $pack" "$here/$pack.sha256" ||
		! (cd "$here" && sha256sum --check --status "$pack.sha256"); then
		refuse "$here/$pack differs from $pack.sha256"
	fi
done

mkdir -p "$dest"
for pack in "${packs[@]}"; do
	install -m 0644 "$here/$pack" "$dest/$pack"
done
install -m 0644 "$here/resource_packs.yml" "$dest/resource_packs.yml"

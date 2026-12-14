#!/bin/bash
# Runs ahead of each instance's start script: checks designer/pit/, mounted
# read-only at /etc/riftal/pit or held there by the release image, against the
# sha256 manifest it carries, then copies pit_index.json and the 15 mine
# position sets and the three farm crop sets into the data folders of RiftalMines, RiftalRanks, RiftalCells,
# RiftalGangs, RiftalRiots, RiftalEffects, RiftalRares, RiftalWelcome and
# RiftalFeedback, and
# execs the command it was given. Any file that is missing or
# differs stops the boot here, naming it, so no instance starts on a set that is
# not the one the level was built with (riftal-infra#1507, spec 026). The
# plugins that read PitGeometry each read it from their own folder; RiftalEffects
# places a player's layer with it (spec 030). RiftalRares gets it because the
# index names its two supply board positions (spec 035). RiftalFeedback gets it
# to hold /feedback back during a riot on a pit layer (spec 040). RiftalCustody gets no
# file: it learns each set from RiftalMines' declaration and keeps no copy of
# the bounds (ADR 014 item 4). The files are identical on every instance, so a
# split changes no map data.
set -euo pipefail

src=/etc/riftal/pit
manifest="$src/pit.sha256"
if [ ! -f "$manifest" ]; then
	echo "$manifest is not mounted; RiftalMines, RiftalRanks, RiftalCells, RiftalGangs, RiftalRiots, RiftalEffects, RiftalRares, RiftalWelcome and RiftalFeedback have no pit index or sets to read from their data folders" >&2
	exit 1
fi

files=(pit_index.json)
for layer in 01 02 03 04 05 06 07 08 09 10 11 12 13 14; do
	files+=("mine_sets/layer_$layer.bin")
done
files+=(mine_sets/contested.bin)
files+=(mine_sets/farm_{wheat,carrots,potatoes}.bin)

for file in "${files[@]}"; do
	if ! grep -q "^[0-9a-f]\{64\}  $file\$" "$manifest"; then
		echo "$file is not named in $manifest" >&2
		exit 1
	fi
done

if ! report=$(cd "$src" && sha256sum --check --quiet "$manifest" 2>&1); then
	echo "pit files differ from $manifest:" >&2
	echo "$report" >&2
	exit 1
fi

for plugin in RiftalMines RiftalRanks RiftalCells RiftalGangs RiftalRiots RiftalEffects RiftalRares RiftalWelcome RiftalFeedback; do
	mkdir -p "/data/plugin_data/$plugin/mine_sets"
	for file in "${files[@]}"; do
		# The release image's sources are mode 0444, and so is the copy an
		# earlier boot left, which only -f can replace.
		cp -f "$src/$file" "/data/plugin_data/$plugin/$file"
	done
done

exec "$@"

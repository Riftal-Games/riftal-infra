#!/bin/bash
# The release image's start command. It assembles the instance's plugin roster
# from /opt/riftal/plugins and hands PocketMine that roster alone, so no phar
# in /plugins or in a reused /plugins volume is ever loaded, and the image tag
# decides which build runs.
#
# RiftalCustody, RiftalAccounts and contracts load on every instance. The
# instance adds RiftalMines, RiftalRanks, RiftalCells and RiftalEconomy by
# naming them in RIFTAL_PLUGINS, separated by spaces or commas. Each plugin's
# config goes to /data/plugin_data on every boot with the database host and
# schema from RIFTAL_DB_HOST and RIFTAL_DB_SCHEMA. The password of each plugin's
# login comes only from RIFTAL_DB_PASSWORD_<PLUGIN> (ADR 008) and a missing one
# stops the boot here, because a plugin that fails to enable takes the whole
# server down. /data is untouched until every check has passed.
#
# deliver-pit-index.sh in /opt/riftal/boot then checks /etc/riftal/pit against
# its manifest and copies the pit index and mine position sets into the data
# folders of the plugins that read them, on every boot. RiftalMines,
# RiftalRanks and RiftalCells fail their enable without them.
#
# Every script plugin in SCRIPTS loads on every instance, and a missing one
# stops the boot. It gates itself on the instance's flags.
#
# The resource packs in /opt/riftal/resource_packs are staged into
# /data/resource_packs on every boot, with the resource_packs.yml that forces
# them, so every joining client is sent the packs the image holds and a client
# that declines is refused.
#
# The image also carries RiftalGangs, RiftalRiots, RiftalPlots and RiftalAnvil.
# This script gives them no login and no config, so none is offered here. The
# dev stack's `instance` loads Gangs from plugins/instance-only/, not from the
# image.
set -euo pipefail

ROOT=/opt/riftal
ALWAYS=(RiftalCustody RiftalAccounts contracts)
OPTIONAL=(RiftalMines RiftalRanks RiftalCells RiftalEconomy)
SCRIPTS=(RiftalDownstreamLimit.php)

refuse() {
	echo "start-release.sh: $1" >&2
	exit 1
}

for var in RIFTAL_DB_HOST RIFTAL_DB_SCHEMA; do
	if ! [[ "${!var:-}" =~ ^[A-Za-z0-9._-]+$ ]]; then
		refuse "$var is unset or not letters, digits, dots, hyphens and underscores"
	fi
done

selected=()
read -ra requested <<<"$(tr , ' ' <<<"${RIFTAL_PLUGINS:-}")"
for name in "${requested[@]}"; do
	if [[ " ${OPTIONAL[*]} " != *" $name "* ]]; then
		refuse "RIFTAL_PLUGINS names $name; the choices are ${OPTIONAL[*]}"
	fi
	selected+=("$name")
done

with_login=(RiftalAccounts "${selected[@]}")
for name in "${with_login[@]}"; do
	var="RIFTAL_DB_PASSWORD_${name#Riftal}"
	var="${var^^}"
	if [ -z "${!var:-}" ]; then
		refuse "$name is in this instance's roster and $var is not set"
	fi
done

read -ra pm_args <<<"${POCKETMINE_ARGS:-}"
for arg in "${pm_args[@]}"; do
	case "$arg" in
	--plugins | --plugins=* | --data | --data=*)
		refuse "POCKETMINE_ARGS carries $arg; the roster and /data are set here"
		;;
	esac
done

roster="$(mktemp -d)"
for name in "${ALWAYS[@]}" "${selected[@]}"; do
	if [ ! -s "$ROOT/plugins/$name.phar" ]; then
		refuse "$ROOT/plugins/$name.phar is missing from this image"
	fi
	cp "$ROOT/plugins/$name.phar" "$roster/"
done
for name in "${SCRIPTS[@]}"; do
	if [ ! -s "$ROOT/plugins/$name" ]; then
		refuse "$ROOT/plugins/$name is missing from this image"
	fi
	cp "$ROOT/plugins/$name" "$roster/"
done
(cd "$roster" && sha256sum -- *.phar *.php | sed 's/^/roster /')

if [ ! -s "$ROOT/resource_packs/stage-resource-pack.sh" ]; then
	refuse "$ROOT/resource_packs/stage-resource-pack.sh is missing from this image"
fi
if [ ! -s "$ROOT/boot/deliver-pit-index.sh" ]; then
	refuse "$ROOT/boot/deliver-pit-index.sh is missing from this image"
fi
bash "$ROOT/resource_packs/stage-resource-pack.sh" /data/resource_packs
# The script execs its arguments once the files are in place.
bash "$ROOT/boot/deliver-pit-index.sh" true

for name in "${with_login[@]}"; do
	mkdir -p "/data/plugin_data/$name"
	sed \
		-e "s/^  host: .*/  host: \"$RIFTAL_DB_HOST\"/" \
		-e "s/^  schema: .*/  schema: \"$RIFTAL_DB_SCHEMA\"/" \
		"$ROOT/plugin_data/$name/config.yml" >"/data/plugin_data/$name/config.yml"
done

cd /opt/pocketmine

ansi_args=()
if [ "${POCKETMINE_ANSI:-auto}" = "1" ] || { [ "${POCKETMINE_ANSI:-auto}" = "auto" ] && [ -t 1 ]; }; then
	ansi_args=(--enable-ansi)
fi

exec php PocketMine-MP.phar --no-wizard "${ansi_args[@]}" --data=/data --plugins="$roster" "${pm_args[@]}"

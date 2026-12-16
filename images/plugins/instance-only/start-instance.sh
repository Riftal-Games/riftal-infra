#!/bin/bash
# The `instance` service's command in images/compose.yaml, and instance-b's
# through ../instance-b/start.sh, which stages a copy with RiftalEconomy.phar,
# RiftalPlots.phar and RiftalEffects.phar alone beside it. PocketMine loads
# plugins from one flat directory and /plugins is the ./plugins bind instance-b
# shares, so the roster is assembled in the container's own disposable
# filesystem: every plugin at the top of /plugins, plus RiftalMines.phar,
# RiftalRanks.phar, RiftalEconomy.phar, RiftalPlots.phar, RiftalGangs.phar,
# RiftalRiots.phar, RiftalCells.phar, RiftalEffects.phar, RiftalRares.phar,
# RiftalWelcome.phar, RiftalAnvil.phar, RiftalEnchants.phar and RiftalLogo.phar
# once built. It mounts nothing and runs as uid 1000, so /data/plugin_data on a
# fresh volume stays writable by PocketMine.
# RiftalItems.phar sits at the top of /plugins, so its config and login are
# handled here without a phar beside this script.
#
# Everything else mirrors the image's start-pocketmine (pmmp-core
# docker/start.sh), which cannot be reused here because it hard-codes
# --plugins=/plugins. selftest.sh pins this copy of that behaviour, and
# check-start-sh.sh fails CI when the image's start.sh is not the version
# recorded in start-sh.sha256, so a change there is noticed but still has to
# be carried here by hand.
set -euo pipefail
shopt -s nullglob

mapfile -t unowned < <(find /data /plugins ! -user pocketmine)
if [ "${#unowned[@]}" -gt 0 ]; then
	echo "=== WARNING ==="
	echo "Detected ${#unowned[@]} files in /data or /plugins not owned by the user \"pocketmine\"!"
	echo "For example:"
	printf '%s\n' "${unowned[@]:0:10}"
	echo "This may cause problems when running the server."
	echo "If you mount /data and /plugins from a local directory, consider running \`chown -R 1000:1000 \$MOUNT\` (replace \$MOUNT with your local directory) (you may need sudo to run this)"
	echo "==============="
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
roster="$(mktemp -d)"
shared=(/plugins/*.php /plugins/*.phar)
if [ "${#shared[@]}" -gt 0 ]; then
	cp "${shared[@]}" "$roster/"
fi

# A source folder loads only through DevTools.phar's FolderPluginLoader, which
# takes a directory holding plugin.yml and src/. Copying it whether or not
# DevTools is present loads it exactly when DevTools is. -L because
# PocketMine follows a symlink where a copied link might dangle.
for dir in /plugins/*/; do
	if [ -e "${dir}plugin.yml" ] && [ -d "${dir}src" ]; then
		cp -RL "${dir%/}" "$roster/"
	fi
done

# POCKETMINE_PLUGINS is "Name[:version] ...", fetched from Poggit when not
# already in /plugins. The download lands in the roster, not /plugins, so
# this instance never writes into the directory instance-b loads from.
# Split on every whitespace, newlines included, as core's unquoted expansion
# does; read -d '' reports failure at end of input, which is expected.
read -ra poggit -d '' <<<"${POCKETMINE_PLUGINS:-}" || true
for plugin in "${poggit[@]}"; do
	IFS=: read -r name version _ <<<"$plugin"
	if [ ! -f "$roster/$name.phar" ]; then
		echo "Installing $name:$version from Poggit"
		wget -O "$roster/$name.phar" "https://poggit.pmmp.io/get/$name/$version"
	fi
done

if [ -f "$here/RiftalMines.phar" ]; then
	# RiftalMines declares depend: [RiftalContracts]. contracts.phar sits at
	# the top of /plugins, already in the roster, and require-accounts.sh has
	# stopped the boot before this script runs when it is not built.
	#
	# The plugin's bundled config names a schema this stack does not have,
	# and it connects on enable, so a wrong config or a refused login takes
	# the whole server down. The mines login's password comes only from
	# RIFTAL_DB_PASSWORD_MINES (ADR 008), so its absence is named here,
	# before PocketMine starts.
	if [ -z "${RIFTAL_DB_PASSWORD_MINES:-}" ]; then
		echo "start-instance.sh: RiftalMines.phar is built and RIFTAL_DB_PASSWORD_MINES is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalMines
	bash "$here/render-config.sh" /data/plugin_data/RiftalMines/config.yml
	cp "$here/RiftalMines.phar" "$roster/"
fi

if [ -f "$here/RiftalRanks.phar" ]; then
	# RiftalRanks declares depend: [RiftalContracts], met by contracts.phar
	# as for RiftalMines above.
	#
	# Without the variable the plugin connects with the config's empty
	# password, MySQL refuses it, and PocketMine shuts the whole server down
	# because a plugin failed to enable. Stopping here names the cause.
	if [ -z "${RIFTAL_DB_PASSWORD_RANKS:-}" ]; then
		echo "start-instance.sh: RiftalRanks.phar is built and RIFTAL_DB_PASSWORD_RANKS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalRanks
	cp "$here/RiftalRanks.config.yml" /data/plugin_data/RiftalRanks/config.yml
	cp "$here/RiftalRanks.phar" "$roster/"
fi

if [ -f "$here/RiftalEconomy.phar" ]; then
	# RiftalEconomy declares depend: [RiftalContracts], met by contracts.phar
	# as for RiftalMines above, and fails its enable without a password for
	# the same reason as RiftalRanks.
	if [ -z "${RIFTAL_DB_PASSWORD_ECONOMY:-}" ]; then
		echo "start-instance.sh: RiftalEconomy.phar is built and RIFTAL_DB_PASSWORD_ECONOMY is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalEconomy
	cp "$here/RiftalEconomy.config.yml" /data/plugin_data/RiftalEconomy/config.yml
	cp "$here/RiftalEconomy.phar" "$roster/"
fi

if [ -f "$here/RiftalPlots.phar" ]; then
	# RiftalPlots declares depend: [RiftalContracts], met by contracts.phar as
	# for RiftalMines above. Its shipped config names a schema this stack does
	# not have and it connects on enable, so a wrong config or a refused login
	# takes the whole server down, as for RiftalRanks.
	if [ -z "${RIFTAL_DB_PASSWORD_PLOTS:-}" ]; then
		echo "start-instance.sh: RiftalPlots.phar is built and RIFTAL_DB_PASSWORD_PLOTS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalPlots
	cp "$here/RiftalPlots.config.yml" /data/plugin_data/RiftalPlots/config.yml
	cp "$here/RiftalPlots.phar" "$roster/"
fi

if [ -f "$here/RiftalGangs.phar" ]; then
	# RiftalGangs declares depend: [RiftalContracts], met by contracts.phar as
	# for RiftalMines above, and fails its enable without a password for the
	# same reason as RiftalRanks. Where the pit is loaded it also refuses to
	# enable without the pit index and sets deliver-pit-index.sh puts in its
	# data folder.
	if [ -z "${RIFTAL_DB_PASSWORD_GANGS:-}" ]; then
		echo "start-instance.sh: RiftalGangs.phar is built and RIFTAL_DB_PASSWORD_GANGS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalGangs
	cp "$here/RiftalGangs.config.yml" /data/plugin_data/RiftalGangs/config.yml
	cp "$here/RiftalGangs.phar" "$roster/"
fi

if [ -f "$here/RiftalRiots.phar" ]; then
	# RiftalRiots declares depend: [RiftalContracts, RiftalAccounts], both at
	# the top of /plugins, and fails its enable without a password for the same
	# reason as RiftalRanks. It reads the world index and, where the pit is
	# loaded, the pit index and sets the delivery scripts put in its data folder.
	if [ -z "${RIFTAL_DB_PASSWORD_RIOTS:-}" ]; then
		echo "start-instance.sh: RiftalRiots.phar is built and RIFTAL_DB_PASSWORD_RIOTS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalRiots
	cp "$here/RiftalRiots.config.yml" /data/plugin_data/RiftalRiots/config.yml
	cp "$here/RiftalRiots.phar" "$roster/"
fi

if [ -f "$here/RiftalCells.phar" ]; then
	# RiftalCells declares depend: [RiftalContracts, RiftalAccounts], both at
	# the top of /plugins and so already in the roster. Its shipped config
	# names a schema this stack does not have and it connects on enable, so
	# without the config copied here and a password it fails its enable, as
	# for RiftalRanks. The pit index it reads is in its data folder from
	# deliver-pit-index.sh.
	if [ -z "${RIFTAL_DB_PASSWORD_CELLS:-}" ]; then
		echo "start-instance.sh: RiftalCells.phar is built and RIFTAL_DB_PASSWORD_CELLS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalCells
	cp "$here/RiftalCells.config.yml" /data/plugin_data/RiftalCells/config.yml
	cp "$here/RiftalCells.phar" "$roster/"
fi

if [ -f "$here/RiftalEffects.phar" ]; then
	# RiftalEffects declares depend: [RiftalContracts, RiftalAccounts], both at
	# the top of /plugins. A refused login does not fail its enable: it logs one
	# error and every player gets the default preferences, so without this
	# refusal a missing password boots a server that stores no choice.
	if [ -z "${RIFTAL_DB_PASSWORD_EFFECTS:-}" ]; then
		echo "start-instance.sh: RiftalEffects.phar is built and RIFTAL_DB_PASSWORD_EFFECTS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalEffects
	cp "$here/RiftalEffects.config.yml" /data/plugin_data/RiftalEffects/config.yml
	cp "$here/RiftalEffects.phar" "$roster/"
fi

# riftal-pm's rig stages this script with no config beside it and delivers
# configs itself, so there is nothing to copy there.
if [ -f "$roster/RiftalItems.phar" ] && [ -f "$here/RiftalItems.config.yml" ]; then
	# A refused login does not fail the plugin's enable: every item registers
	# and each craft that burns a serial is refused, so a missing password
	# would boot a server that looks sound.
	if [ -z "${RIFTAL_DB_PASSWORD_ITEMS:-}" ]; then
		echo "start-instance.sh: RiftalItems.phar is built and RIFTAL_DB_PASSWORD_ITEMS is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalItems
	cp "$here/RiftalItems.config.yml" /data/plugin_data/RiftalItems/config.yml
fi

if [ -f "$here/RiftalRares.phar" ]; then
	# RiftalRares declares depend: [RiftalContracts, RiftalAccounts,
	# RiftalItems], all at the top of /plugins. It seeds and claims in the pit,
	# which this instance alone hosts (spec 035), and connects on enable.
	if [ -z "${RIFTAL_DB_PASSWORD_RARES:-}" ]; then
		echo "start-instance.sh: RiftalRares.phar is built and RIFTAL_DB_PASSWORD_RARES is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalRares
	cp "$here/RiftalRares.config.yml" /data/plugin_data/RiftalRares/config.yml
	cp "$here/RiftalRares.phar" "$roster/"
fi

if [ -f "$here/RiftalWelcome.phar" ]; then
	# RiftalWelcome declares depend: [RiftalContracts, RiftalAccounts], both at
	# the top of /plugins. It runs its beats in the pit, so it loads here alone
	# (spec 034).
	if [ -z "${RIFTAL_DB_PASSWORD_WELCOME:-}" ]; then
		echo "start-instance.sh: RiftalWelcome.phar is built and RIFTAL_DB_PASSWORD_WELCOME is not set; the instance takes it from images/.env" >&2
		exit 1
	fi
	mkdir -p /data/plugin_data/RiftalWelcome
	cp "$here/RiftalWelcome.config.yml" /data/plugin_data/RiftalWelcome/config.yml
	cp "$here/RiftalWelcome.phar" "$roster/"
fi

if [ -f "$here/RiftalAnvil.phar" ]; then
	# RiftalAnvil declares depend: [RiftalContracts, RiftalItems], both at the
	# top of /plugins (ADR 029). It holds no table, so it has no login, and its
	# config.yml is the one the phar saves.
	cp "$here/RiftalAnvil.phar" "$roster/"
fi

if [ -f "$here/RiftalEnchants.phar" ]; then
	# RiftalEnchants declares depend: [RiftalContracts, RiftalItems], both at the
	# top of /plugins (spec 037). It holds no table, so it has no login, and its
	# config.yml is the one the phar saves.
	cp "$here/RiftalEnchants.phar" "$roster/"
fi

if [ -f "$here/RiftalLogo.phar" ]; then
	# RiftalLogo opens no database connection and carries no login, so nothing
	# is rendered onto the volume.
	cp "$here/RiftalLogo.phar" "$roster/"
fi

# RiftalAnvil, RiftalEnchants and RiftalLogo save their phar's config.yml only
# where none exists, so a file kept on the volume would override the build being started.
rm -f /data/plugin_data/RiftalAnvil/config.yml /data/plugin_data/RiftalEnchants/config.yml /data/plugin_data/RiftalLogo/config.yml

# RIFTAL_RESOURCE_PACK=on stages the packs in /plugins/resource_packs into
# /data/resource_packs, with the resource_packs.yml that forces them, so a
# joining client is sent the packs and refused when it declines. It is off
# unless asked for, so no rig or dev stack boots with a forced pack by accident.
# /data is a volume that outlives the container, so off removes what an earlier
# boot with on staged, or the volume would keep forcing the packs.
case "${RIFTAL_RESOURCE_PACK:-off}" in
on) bash /plugins/resource_packs/stage-resource-pack.sh /data/resource_packs ;;
off)
	rm -f /data/resource_packs/resource_packs.yml
	for pack in /plugins/resource_packs/*.mcpack; do
		rm -f "/data/resource_packs/${pack##*/}"
	done
	;;
*)
	echo "start-instance.sh: RIFTAL_RESOURCE_PACK is \"$RIFTAL_RESOURCE_PACK\"; the choices are on and off" >&2
	exit 1
	;;
esac

cd /opt/pocketmine
read -ra pm_args <<<"${POCKETMINE_ARGS:-}"

# Colour by default only on a real TTY, so a captured log stays greppable.
ansi_args=()
if [ "${POCKETMINE_ANSI:-auto}" = "1" ] || { [ "${POCKETMINE_ANSI:-auto}" = "auto" ] && [ -t 1 ]; }; then
	ansi_args=(--enable-ansi)
fi

exec php PocketMine-MP.phar --no-wizard "${ansi_args[@]}" --data=/data --plugins="$roster" "${pm_args[@]}"

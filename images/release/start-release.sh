#!/bin/bash
# The release image's start command. It assembles the instance's plugin roster
# from /opt/riftal/plugins and hands PocketMine that roster alone, so no phar
# in /plugins or in a reused /plugins volume is ever loaded, and the image tag
# decides which build runs.
#
# RiftalCustody, RiftalAccounts, contracts, RiftalEffects and RiftalItems load on
# every instance; RiftalEffects keeps each player's effect settings in the shared
# database (spec 030), and an instance without RiftalItems decodes a stored
# riftal: item as air (spec 036). The instance adds RiftalMines, RiftalRanks,
# RiftalCells, RiftalEconomy, RiftalGangs, RiftalRiots, RiftalPlots, RiftalAnvil,
# RiftalLogo, RiftalRares, RiftalWelcome, RiftalEnchants and RiftalFeedback by
# naming them in RIFTAL_PLUGINS, separated by spaces or commas.
# Each plugin with a database login has its config go to /data/plugin_data on
# every boot with the database host and schema from RIFTAL_DB_HOST and
# RIFTAL_DB_SCHEMA, and an image config it would render without exactly one host
# line and one schema line to rewrite stops the boot. The password of each plugin's
# login comes only from RIFTAL_DB_PASSWORD_<PLUGIN> (ADR 008) and a missing one
# stops the boot here, because a plugin that fails to enable takes the whole
# server down. RiftalAnvil, RiftalLogo and RiftalEnchants have no login, so
# they get no password and no rendered config. A missing or invalid
# INSTANCE_ID stops the boot for the same reason as a missing password. /data is
# untouched until every check has passed. A file under /data that pocketmine does
# not own is named in a warning and the boot goes on.
#
# deliver-pit-index.sh in /opt/riftal/boot then checks /etc/riftal/pit against
# its manifest and copies the pit index and mine position sets into the data
# folders of the plugins that read them, on every boot. RiftalMines,
# RiftalRanks and RiftalCells fail their enable without them, and RiftalEffects
# logs an error and tracks no layer.
#
# RIFTAL_MINES_CONFIG names a file, mounted by the operator, that is rendered
# for RiftalMines in place of the image's config, so the instance and not the
# image tag decides which mines it serves. Once it is set, a file that cannot
# serve stops the boot and the image's config is never used instead. No rendered
# config carries a whole-line comment, from either source.
#
# Every script plugin in SCRIPTS loads on every instance, and a missing one
# stops the boot. RiftalDownstreamLimit gates itself on the instance's flags,
# RiftalCapture holds only on a request in /capture, warning without one,
# RiftalNetherNetTimeout lengthens the NetherNet negotiation, which does nothing
# on a RakNet-only instance, RiftalDifficulty runs every level on normal
# difficulty whatever its own level.dat stores, and RiftalHeartbeat writes the
# main thread heartbeat the image's healthcheck requires beside the RakNet pong.
# RiftalPitTime holds the level named pit at late afternoon and does nothing on an
# instance without one.
#
# No dev or test plugin is ever loaded. The boot stops when a name this script
# holds, or the file name or declared name of a plugin in the assembled roster, is
# on the list in dev-plugins.sh, and when a declared name cannot be read.
#
# boot-gate.sh in /opt/riftal/boot runs before everything else, so a refused
# boot counts as a start too. Under a restart policy, three starts each under
# 120 s apart park the container: the gate never returns, and the image's
# healthcheck reads it as unhealthy. The gate writes only /tmp.
#
# The last step before PocketMine waits, up to RIFTAL_DB_WAIT_SECONDS, for
# RIFTAL_DB_HOST to answer on port 3306, so an instance the engine starts at a
# host's boot, ahead of MySQL, does not fail on a missing database.
#
# The image delivers its own world index and levels (ADR 043). Before /data is
# written the boot refuses a /etc/riftal that does not match the digest list the
# image carries, a RIFTAL_LEVEL_ZONES zone the list lacks, and any value of
# RIFTAL_LEVEL_ZONES and POCKETMINE_ARGS that level-args.sh, the rule CI applies
# to every instance definition, finds fault with. It then delivers the index and
# seeds the zones with the scripts in /opt/riftal/boot. No variable skips any of
# these steps, and one that moves where seed-levels.sh reads or writes
# (RIFTAL_LEVELS_DIR, RIFTAL_WORLDS_DIR, RIFTAL_SEED_CHOWN) stops the boot.
#
# Every boot writes three NetherNet ICE settings into /data/pocketmine.yml, since
# argv cannot carry a list (ADR 056 item 3): transport.nethernet.ice-udp-mux and
# port-range from RIFTAL_NETHERNET_ICE_UDP_MUX and RIFTAL_NETHERNET_ICE_PORTS,
# which are false with 19140-19160 or true with 19140-19140, and
# advertise-addresses, one IPv4 address from RIFTAL_NETHERNET_ADVERTISE,
# 127.0.0.1 when that is unset. The file starts as core's own default when /data
# has none. Every other value is kept; comments are not. A file that cannot be
# rewritten that way stops the boot.
#
# The same file's worlds section is written here and nowhere else: one entry for
# each zone in RIFTAL_LEVEL_ZONES but the instance's --level-name, which core
# loads as its default level. Core prepares every entry before any plugin that
# loads after the worlds enables, and generates a level for an entry whose folder
# holds none, so once seed-levels.sh has run, a zone whose /data/worlds folder is
# not a readable level carrying the manifest seed-levels.sh copies in stops the
# boot. An entry from an earlier file is not kept, and an instance that lists one
# zone gets an empty section.
#
# The resource packs in /opt/riftal/resource_packs are staged into
# /data/resource_packs on every boot, with the resource_packs.yml that forces
# them, so every joining client is sent the packs the image holds and a client
# that declines is refused.
#
# Core moves server.log into /data/log_archive each time it reaches 32 MB. The
# newest ten of those are kept: older ones are removed before PocketMine starts
# and every RIFTAL_LOG_PRUNE_SECONDS, a day unless set, while it runs. server.log
# and every other file stay.
#
# PocketMine starts with --enable-query=0, so it answers no query. The server
# list takes its counts from the RakNet pong and the NetherNet answer.
set -euo pipefail

ROOT=/opt/riftal
ALWAYS=(RiftalCustody RiftalAccounts contracts RiftalEffects RiftalItems)
OPTIONAL=(RiftalMines RiftalRanks RiftalCells RiftalEconomy RiftalGangs RiftalRiots RiftalPlots RiftalAnvil RiftalLogo RiftalRares RiftalWelcome RiftalEnchants RiftalFeedback)
NO_LOGIN=(RiftalAnvil RiftalLogo RiftalEnchants)
SCRIPTS=(RiftalDownstreamLimit.php RiftalCapture.php RiftalNetherNetTimeout.php RiftalDifficulty.php RiftalPitTime.php RiftalHeartbeat.php)
BOOT=$ROOT/boot
DIGESTS=$BOOT/etc-riftal.sha256
LEVELS=/etc/riftal/levels
PM_YML=/data/pocketmine.yml
PM_YML_DEFAULT=phar:///opt/pocketmine/PocketMine-MP.phar/resources/pocketmine.yml
LOG_ARCHIVE=/data/log_archive
LOGS_KEPT=10

refuse() {
	echo "start-release.sh: $1" >&2
	exit 1
}

# $1 a level manifest. Prints its content_sha256, nothing when it holds none.
content_sha256() {
	sed -n 's/^ *"content_sha256": *"\([0-9a-f]\{64\}\)",\{0,1\} *$/\1/p' "$1" 2>/dev/null || true
}

# $1 a zone core is told to load. Prints what makes /data/worlds/$1 something core
# would generate over or cannot read, and returns 1, or prints nothing for a
# seeded level. Core generates a level when a folder holds no level it can
# match, and stops on one it matches and cannot read.
level_fault() {
	local dir=/data/worlds/$1
	if [ ! -d "$dir" ]; then
		echo "$dir is not a folder"
	elif [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
		echo "$dir cannot be read by this user"
	elif [ ! -f "$dir/level.dat" ] || [ ! -r "$dir/level.dat" ]; then
		echo "$dir holds no readable level.dat"
	elif [ -z "$(content_sha256 "$dir/level-manifest.json")" ]; then
		echo "$dir holds no level-manifest.json with a content_sha256, so seed-levels.sh did not put it there"
	else
		return 0
	fi
	return 1
}

# $1 a plugin with a database login. Prints the file its config is rendered from.
config_source() {
	if [ "$1" = RiftalMines ] && [ -n "${RIFTAL_MINES_CONFIG+x}" ]; then
		printf '%s\n' "$RIFTAL_MINES_CONFIG"
	else
		printf '%s\n' "$ROOT/plugin_data/$1/config.yml"
	fi
}

# Core names an archived log server.<date>T<time>.<n>.log, so the names sort
# oldest first.
prune_log_archive() {
	[ -d "$LOG_ARCHIVE" ] || return 0
	find "$LOG_ARCHIVE" -maxdepth 1 -type f -name 'server.*.log' -print0 |
		LC_ALL=C sort -z | head -z -n "-$LOGS_KEPT" | xargs -0r rm -f --
}

# $1 the file to read, $2 the file to write, $3 ice-udp-mux, $4 and $5 the ends of
# port-range, $6 the advertised address, $7 the zones core loads beside its default
# level, separated by spaces. Prints why on a failure.
render_pocketmine_yml() {
	php -- "$@" <<'PHP'
<?php
[, $source, $out, $mux, $low, $high, $address, $levels] = $argv;
set_error_handler(static function(int $severity, string $message) : bool{
	throw new RuntimeException($message);
});
// Core quotes these keys before it parses the file (Config::fixYAMLIndexes).
$read = static fn(string $text) => yaml_parse(preg_replace(
	'#^( *)(y|Y|yes|Yes|YES|n|N|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF)( *)\:#m',
	'$1"$2"$3:',
	$text
), -1);
$map = static function(mixed $value, string $name) : array{
	if(!is_array($value) || ($value !== [] && array_is_list($value))){
		throw new RuntimeException("$name is not a mapping");
	}
	return $value;
};
try{
	$documents = $read(file_get_contents($source));
	if(!is_array($documents) || count($documents) !== 1){
		throw new RuntimeException("it is not one YAML document");
	}
	$config = $map($documents[0], "the document");
	$transport = $map($config["transport"] ?? [], "transport");
	$nethernet = $map($transport["nethernet"] ?? [], "transport.nethernet");
	$nethernet["ice-udp-mux"] = $mux === "true";
	$nethernet["port-range"] = [(int) $low, (int) $high];
	$nethernet["advertise-addresses"] = [$address];
	$transport["nethernet"] = $nethernet;
	$config["transport"] = $transport;
	$config["worlds"] = array_fill_keys($levels === "" ? [] : explode(" ", $levels), []);
	foreach(array_keys($config["worlds"]) as $name){
		// Core skips an entry whose key is not a string, and PHP makes a key of digits an integer.
		if(!is_string($name)){
			throw new RuntimeException("the level name $name is all digits, which core reads as a number and never loads");
		}
	}
	$text = yaml_emit($config, YAML_UTF8_ENCODING);
	if($read($text) !== [$config]){
		throw new RuntimeException("writing it back would change another value");
	}
	file_put_contents($out, $text);
}catch(Throwable $e){
	echo $e->getMessage(), PHP_EOL;
	exit(1);
}
PHP
}

# A child with no arguments returns unless it parks. RIFTAL_BOOT_STARTS moves
# the start times for the gate's self-test, and here it could put them on /data
# or somewhere they never add up, so the gate does not see it.
env -u RIFTAL_BOOT_STARTS "$BOOT/boot-gate.sh"

# seed-levels.sh reads these to serve deploy/wipe-volumes.sh. A boot that
# honoured them would seed from a folder this image did not verify, or away from
# /data/worlds.
for var in RIFTAL_LEVELS_DIR RIFTAL_WORLDS_DIR RIFTAL_SEED_CHOWN; do
	if [ -n "${!var+x}" ]; then
		refuse "$var is set; it belongs to deploy/wipe-volumes.sh and no instance sets it"
	fi
done

for var in RIFTAL_DB_HOST RIFTAL_DB_SCHEMA; do
	if ! [[ "${!var:-}" =~ ^[A-Za-z0-9._-]+$ ]]; then
		refuse "$var is unset or not letters, digits, dots, hyphens and underscores"
	fi
done

# The rule of InstanceIdentity in riftal-game's contracts, which RiftalAccounts,
# on every roster, applies at enable: 1 to 64 bytes, all ASCII. Tools count the
# bytes, since ${#INSTANCE_ID} counts characters under a multibyte locale.
if [ -z "${INSTANCE_ID:-}" ]; then
	refuse "INSTANCE_ID is unset or empty"
fi
if [ "$(printf %s "$INSTANCE_ID" | wc -c)" -gt 64 ]; then
	refuse "INSTANCE_ID is over 64 bytes"
fi
if [ "$(printf %s "$INSTANCE_ID" | LC_ALL=C tr -d '\000-\177' | wc -c)" -gt 0 ]; then
	refuse "INSTANCE_ID holds a byte outside ASCII"
fi

if [ ! -f "$BOOT/dev-plugins.sh" ]; then
	refuse "$BOOT/dev-plugins.sh is missing from this image"
fi
# shellcheck source=../plugins/dev-plugins.sh
. "$BOOT/dev-plugins.sh"
for name in "${ALWAYS[@]}" "${OPTIONAL[@]}" "${SCRIPTS[@]}"; do
	if dev_plugin "$name"; then
		refuse "the roster names $name, a dev plugin, which no release loads"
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

with_login=(RiftalAccounts RiftalEffects RiftalItems)
for name in "${selected[@]}"; do
	if [[ " ${NO_LOGIN[*]} " != *" $name "* ]]; then
		with_login+=("$name")
	fi
done
for name in "${with_login[@]}"; do
	var="RIFTAL_DB_PASSWORD_${name#Riftal}"
	var="${var^^}"
	if [ -z "${!var:-}" ]; then
		refuse "$name is in this instance's roster and $var is not set"
	fi
done

# The sed that renders a config passes over a line it does not match, which
# would leave the image's own host or schema in force.
for name in "${with_login[@]}"; do
	config=$ROOT/plugin_data/$name/config.yml
	# A file that stands in for the image's is checked with RIFTAL_MINES_CONFIG.
	if [ "$(config_source "$name")" != "$config" ]; then
		continue
	fi
	for key in host schema; do
		found="$(grep -c "^  $key: " "$config")" || true
		if [ "$found" != 1 ]; then
			refuse "$config has ${found:-0} \"  $key: \" lines and needs exactly one"
		fi
	done
done

read -ra pm_args <<<"${POCKETMINE_ARGS:-}"
for arg in "${pm_args[@]}"; do
	case "$arg" in
	--plugins | --plugins=* | --data | --data=*)
		refuse "POCKETMINE_ARGS carries $arg; the roster and /data are set here"
		;;
	esac
done

if [ -n "${RIFTAL_MINES_CONFIG+x}" ]; then
	config=$RIFTAL_MINES_CONFIG
	named="RIFTAL_MINES_CONFIG names '$config'"
	if [[ " ${selected[*]} " != *" RiftalMines "* ]]; then
		refuse "RIFTAL_MINES_CONFIG is set and RIFTAL_PLUGINS does not name RiftalMines"
	fi
	if [ ! -f "$config" ] || [ ! -r "$config" ]; then
		refuse "$named, which is not a readable file"
	fi
	# The render empties its destination before it reads the source.
	if [ "$config" -ef /data/plugin_data/RiftalMines/config.yml ]; then
		refuse "$named, which this boot overwrites"
	fi
	# A line the render does not match keeps the file's own host or schema.
	for key in host schema; do
		found="$(grep -c "^  $key: " "$config")" || true
		if [ "$found" != 1 ]; then
			refuse "$named, which has $found \"  $key: \" lines and needs exactly one"
		fi
	done
	# The plugin fills an absent top-level key from the config in its phar, which
	# would serve mines this file does not name. "pit: ~" serves no pit mine.
	for key in worlds pit; do
		if ! grep -q "^$key:" "$config"; then
			refuse "$named, which has no top-level $key: key"
		fi
	done
	# The render drops whole-line comments, so only the other lines are judged.
	body="$(sed '/^[[:space:]]*#/d' "$config")"
	# riftal_dev is the dev stack's schema, which only the rewritten lines may hold.
	others="$(grep -vE '^  (host|schema): ' <<<"$body")" || true
	if grep -qF riftal_dev <<<"$others"; then
		refuse "$named, which names riftal_dev beyond its comments, host line and schema line"
	fi
	# The rendered file lands on the /data volume and in its backups (ADR 008).
	passwords="$(grep -iE "(^|[[:space:]{,])[\"']?password[\"']?[[:space:]]*:" <<<"$body")" || true
	if [ -n "$passwords" ] && grep -qvE "^[[:space:]]*password:[[:space:]]*(\"\"|'')[[:space:]]*$" <<<"$passwords"; then
		refuse "$named, which holds a password; it comes only from RIFTAL_DB_PASSWORD_MINES"
	fi
fi

if [ ! -f "$BOOT/level-args.sh" ]; then
	refuse "$BOOT/level-args.sh is missing from this image"
fi
# shellcheck source=../plugins/level-args.sh
. "$BOOT/level-args.sh"

if ! out="$(sha256sum -c --quiet "$DIGESTS" 2>&1)"; then
	refuse "/etc/riftal is not what this image delivers, so $DIGESTS does not check: $out"
fi

if ! findings="$(level_findings "${RIFTAL_LEVEL_ZONES-}" "${POCKETMINE_ARGS-}")"; then
	while IFS= read -r line; do
		echo "start-release.sh: $line" >&2
	done <<<"$findings"
	exit 1
fi

read -ra zones <<<"$RIFTAL_LEVEL_ZONES"
for zone in "${zones[@]}"; do
	if ! awk -v want="$LEVELS/$zone/level-manifest.json" '$2 == want { found = 1 } END { exit !found }' "$DIGESTS"; then
		refuse "RIFTAL_LEVEL_ZONES lists $zone and this image carries no level $zone"
	fi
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
if ! plugins="$(php -r "$DEV_PLUGIN_SCAN" "$roster")"; then
	refuse "the roster cannot all be read, so it cannot be checked for a dev plugin"
fi
dev="$(dev_plugin_matches <<<"$plugins")"
if [ -n "$dev" ]; then
	refuse "the roster holds a dev plugin, which no release loads: ${dev//$'\n'/; }"
fi
(cd "$roster" && sha256sum -- *.phar *.php | sed 's/^/roster /')

if [ ! -s "$ROOT/resource_packs/stage-resource-pack.sh" ]; then
	refuse "$ROOT/resource_packs/stage-resource-pack.sh is missing from this image"
fi
if [ ! -s "$ROOT/boot/deliver-pit-index.sh" ]; then
	refuse "$ROOT/boot/deliver-pit-index.sh is missing from this image"
fi

for var in RIFTAL_NETHERNET_ICE_PORTS RIFTAL_NETHERNET_ICE_UDP_MUX; do
	if [ -z "${!var:-}" ]; then
		refuse "$var is unset or empty"
	fi
done
ice_ports=$RIFTAL_NETHERNET_ICE_PORTS
ice_mux=$RIFTAL_NETHERNET_ICE_UDP_MUX
case "$ice_mux,$ice_ports" in
false,19140-19160 | true,19140-19140) ;;
*)
	refuse "RIFTAL_NETHERNET_ICE_UDP_MUX=$ice_mux with RIFTAL_NETHERNET_ICE_PORTS=$ice_ports is neither false with 19140-19160 nor true with 19140-19140"
	;;
esac
advertise=${RIFTAL_NETHERNET_ADVERTISE-127.0.0.1}
octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
if ! [[ $advertise =~ ^$octet(\.$octet){3}$ ]] || [ "$advertise" = 0.0.0.0 ]; then
	refuse "RIFTAL_NETHERNET_ADVERTISE is '$advertise', not one IPv4 address other than 0.0.0.0"
fi

log_prune=${RIFTAL_LOG_PRUNE_SECONDS-86400}
if ! [[ $log_prune =~ ^[1-9][0-9]*$ ]]; then
	refuse "RIFTAL_LOG_PRUNE_SECONDS is '$log_prune', not a number of seconds above 0"
fi

default_level=
for arg in "${pm_args[@]}"; do
	case "$arg" in
	--level-name=*) default_level=${arg#--level-name=} ;;
	esac
done
load_zones=()
for zone in "${zones[@]}"; do
	if [ "$zone" != "$default_level" ]; then
		load_zones+=("$zone")
	fi
done

# Rendered outside /data, so a file that cannot be rewritten stops the boot
# before /data is written.
pm_yml_source=$PM_YML_DEFAULT
if [ -e "$PM_YML" ] || [ -L "$PM_YML" ]; then
	if [ -L "$PM_YML" ] || [ ! -f "$PM_YML" ] || [ ! -r "$PM_YML" ]; then
		refuse "$PM_YML is not a readable regular file"
	fi
	pm_yml_source=$PM_YML
fi
pm_yml_new="$(mktemp)"
if ! out="$(render_pocketmine_yml "$pm_yml_source" "$pm_yml_new" "$ice_mux" "${ice_ports%-*}" "${ice_ports#*-}" "$advertise" "${load_zones[*]}" 2>&1)"; then
	refuse "$pm_yml_source cannot take the NetherNet settings: $out"
fi

# Not a refusal: the server may never need to write such a file.
mapfile -t unowned < <(find /data ! -user pocketmine)
if [ "${#unowned[@]}" -gt 0 ]; then
	echo "=== WARNING ==="
	echo "Detected ${#unowned[@]} files in /data not owned by the user \"pocketmine\"!"
	echo "For example:"
	printf '%s\n' "${unowned[@]:0:10}"
	echo "This may cause problems when running the server."
	echo "Consider running \`chown -R 1000:1000\` on what is mounted at /data."
	echo "==============="
fi

bash "$ROOT/resource_packs/stage-resource-pack.sh" /data/resource_packs
# The script execs its arguments once the files are in place.
bash "$ROOT/boot/deliver-pit-index.sh" true

for name in "${with_login[@]}"; do
	config="$(config_source "$name")"
	if [ "$config" != "$ROOT/plugin_data/$name/config.yml" ]; then
		echo "mines-config $(sha256sum <"$config" | cut -d' ' -f1)  $config"
	fi
	mkdir -p "/data/plugin_data/$name"
	sed \
		-e '/^[[:space:]]*#/d' \
		-e "s/^  host: .*/  host: \"$RIFTAL_DB_HOST\"/" \
		-e "s/^  schema: .*/  schema: \"$RIFTAL_DB_SCHEMA\"/" \
		"$config" >"/data/plugin_data/$name/config.yml"
done

# RiftalAnvil, RiftalEnchants and RiftalLogo save their phar's config.yml only
# where none exists, so a file kept on the volume would override this image's.
rm -f /data/plugin_data/RiftalAnvil/config.yml /data/plugin_data/RiftalEnchants/config.yml /data/plugin_data/RiftalLogo/config.yml

for zone in "${zones[@]}"; do
	if [ -e "/data/worlds/$zone" ]; then
		seeded="$(content_sha256 "/data/worlds/$zone/level-manifest.json")"
		tag_sha="$(content_sha256 "$LEVELS/$zone/level-manifest.json")"
		if [ "$seeded" != "$tag_sha" ]; then
			echo "LEVEL DIFFERS $zone seeded=${seeded:-none} tag=$tag_sha"
		fi
	fi
done

"$BOOT/deliver-world-index.sh" || refuse "deliver-world-index.sh failed"
"$BOOT/seed-levels.sh" || refuse "seed-levels.sh failed"

# Before the rename below, so a refused boot leaves the file as it was.
for zone in "${load_zones[@]}"; do
	if ! fault="$(level_fault "$zone")"; then
		refuse "core would generate zone $zone, which the worlds section names: $fault"
	fi
done

# The rename replaces the file in one step, so a killed boot never leaves part of
# it, and a file that was there keeps its mode.
cat "$pm_yml_new" >"$PM_YML.new"
if [ -f "$PM_YML" ]; then
	chmod --reference="$PM_YML" "$PM_YML.new"
fi
mv -f "$PM_YML.new" "$PM_YML"

# After a host reboot the engine starts this container without waiting for the
# database, and a plugin that cannot reach it takes the whole server down within
# seconds. The wait ends in a refusal after RIFTAL_DB_WAIT_SECONDS, 180 unless set,
# which is past the boot gate's 120 s, so a database that is slow to come back is
# retried for as long as it takes and the gate never parks the game. 0 does not
# wait. Only the database's port is read, never the schema or a login.
db_wait=${RIFTAL_DB_WAIT_SECONDS-180}
if ! [[ $db_wait =~ ^[0-9]+$ ]]; then
	refuse "RIFTAL_DB_WAIT_SECONDS is '$db_wait', not a number of seconds"
fi
if [ "$db_wait" -gt 0 ]; then
	waited=0
	while ! timeout 3 bash -c 'exec 3<>"/dev/tcp/$0/3306"' "$RIFTAL_DB_HOST" 2>/dev/null; do
		if [ "$waited" -ge "$db_wait" ]; then
			refuse "$RIFTAL_DB_HOST did not answer on port 3306 within ${db_wait}s"
		fi
		sleep 2
		waited=$((waited + 2))
	done
	if [ "$waited" -gt 0 ]; then
		echo "database wait: $RIFTAL_DB_HOST answered on port 3306 after ${waited}s"
	fi
fi

# A log that cannot be removed is no reason to keep the game down. The loop ends
# with the container.
echo "log archive: the newest $LOGS_KEPT are kept, checked every ${log_prune}s"
prune_log_archive || echo "start-release.sh: $LOG_ARCHIVE could not be cleared of old logs" >&2
while sleep "$log_prune"; do
	prune_log_archive || echo "start-release.sh: $LOG_ARCHIVE could not be cleared of old logs" >&2
done &

cd /opt/pocketmine

ansi_args=()
if [ "${POCKETMINE_ANSI:-auto}" = "1" ] || { [ "${POCKETMINE_ANSI:-auto}" = "auto" ] && [ -t 1 ]; }; then
	ansi_args=(--enable-ansi)
fi

exec php PocketMine-MP.phar --no-wizard "${ansi_args[@]}" --data=/data --plugins="$roster" --enable-query=0 "${pm_args[@]}"

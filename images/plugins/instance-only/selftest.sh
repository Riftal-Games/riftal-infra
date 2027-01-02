#!/usr/bin/env bash
# Self-test for how images/compose.yaml loads RiftalMines (riftal-infra#213)
# and RiftalAccounts (riftal-infra#465), RiftalRanks (riftal-infra#558) and
# RiftalEconomy (riftal-infra#887) and RiftalPlots (riftal-infra#345), and for
# start-instance.sh and require-accounts.sh, the scripts that load them. Also pins crash
# auto-report and the update check off on every PocketMine service,
# designer/stack's included, and covers deliver-world-index.sh and the index mount both instances boot with
# (riftal-infra#293), the pit delivery and mount beside them (riftal-infra#1507), the memory and CPU limits on mysql and both
# instances (riftal-infra#460), and the seed step and lumber level mount that
# `instance` alone carries (riftal-infra#1324). RiftalGangs (riftal-infra#697)
# and RiftalCells (riftal-infra#1545) load the way RiftalRanks does, and
# RiftalEffects (riftal-infra#1539) loads on both instances. RiftalRiots and
# RiftalAnvil (riftal-infra#1714) load on `instance` alone.
#
# It reads the compose model docker compose resolves, renders the config into
# a scratch directory, and runs start-instance.sh there with php and wget
# stubbed. It also covers link-replaced.sh, which it runs against scratch
# fixtures in a throwaway php:8.3-cli-alpine container, so it needs Docker and
# that image, but neither the dev stack nor a built RiftalMines.phar,
# RiftalRanks.phar, RiftalEconomy.phar, RiftalPlots.phar, RiftalGangs.phar,
# RiftalRiots.phar, RiftalCells.phar, RiftalEffects.phar or RiftalAnvil.phar.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE="$DIR/../../compose.yaml"
SPEC="$DIR/../../../designer/specs/lumber.json"
command -v jq >/dev/null || { printf '::error::jq is required\n'; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
ACCOUNTS_PW=selftestAccountsPassword01
RANKS_PW=selftestRanksPassword0001
ECONOMY_PW=selftestEconomyPassword01
GANGS_PW=selftestGangsPassword0001
MINES_PW=selftestMinesPassword0001
PLOTS_PW=selftestPlotsPassword0001
CELLS_PW=selftestCellsPassword0001
EFFECTS_PW=selftestEffectsPassword01
ITEMS_PW=selftestItemsPassword0001
RARES_PW=selftestRaresPassword0001
WELCOME_PW=selftestWelcomePassword01
RIOTS_PW=selftestRiotsPassword0001
printf 'MYSQL_ROOT_PASSWORD=x\nINSTANCE_ID=a\nINSTANCE_B_ID=b\nDESIGNBRIDGE_TOKEN=t\nRIFTAL_DB_PASSWORD_ACCOUNTS=%s\nRIFTAL_DB_PASSWORD_RANKS=%s\nRIFTAL_DB_PASSWORD_ECONOMY=%s\nRIFTAL_DB_PASSWORD_MINES=%s\nRIFTAL_DB_PASSWORD_PLOTS=%s\nRIFTAL_DB_PASSWORD_GANGS=%s\nRIFTAL_DB_PASSWORD_CELLS=%s\nRIFTAL_DB_PASSWORD_EFFECTS=%s\nRIFTAL_DB_PASSWORD_ITEMS=%s\nRIFTAL_DB_PASSWORD_RARES=%s\nRIFTAL_DB_PASSWORD_WELCOME=%s\nRIFTAL_DB_PASSWORD_RIOTS=%s\n' \
  "$ACCOUNTS_PW" "$RANKS_PW" "$ECONOMY_PW" "$MINES_PW" "$PLOTS_PW" "$GANGS_PW" "$CELLS_PW" "$EFFECTS_PW" "$ITEMS_PW" "$RARES_PW" "$WELCOME_PW" "$RIOTS_PW" > "$work/env"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=232
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

model() { docker compose -f "$1" --env-file "$work/env" config --format json; }

# $1 sed script applied to the real compose file; prints the resulting compose model
edited() { sed "$1" "$COMPOSE" > "$work/compose.yaml"; model "$work/compose.yaml"; }

# Docker creates a missing mountpoint as root. Inside the ./plugins bind that
# is a root-owned stray in the host directory instance-b loads from; inside
# the /data volume it is a plugin_data PocketMine cannot write to.
nested() {
  jq -r '.services[] | .volumes[]? | .target
    | select(test("^/(plugins|data)/"))' <<<"$1"
}

# Services other than `instance` that run its start script or mount anything
# from instance-only/.
leaks() {
  jq -r '.services | to_entries[] | select(.key != "instance")
    | select((.value.command // [] | tostring | test("start-instance"))
      or any(.value.volumes[]?; .source // "" | test("instance-only")))
    | .key' <<<"$1"
}

printf '\n== RiftalMines loads on `instance` and nowhere else\n'
real="$(model "$COMPOSE")"
check "instance runs start-instance.sh from its ./plugins bind" \
  'jq -e ".services.instance | .command[-2:] == [\"bash\", \"/plugins/instance-only/start-instance.sh\"]
    and any(.volumes[]; .target == \"/plugins\" and (.source | endswith(\"images/plugins\")))" \
    <<<"$real" >/dev/null'
check "no service mounts anything inside /plugins or /data" '[ -z "$(nested "$real")" ]'
check "a file mounted inside /data is caught" \
  '[ "$(nested "$(edited "/- riftal-world:\/data/a\      - ./x.yml:/data/plugin_data/x.yml:ro")")" = /data/plugin_data/x.yml ]'
check "no other service loads RiftalMines" '[ -z "$(leaks "$real")" ]'
check "a copy mounting instance-only on instance-b is caught" \
  '[ "$(leaks "$(edited "/- riftal-world-b:\/data/a\      - ./plugins/instance-only:/i:ro")")" = instance-b ]'

printf '\n== no PocketMine service uploads a crash dump, checks for updates or reports usage (riftal-infra#232, #1298, #1690)\n'
DESIGNER="$DIR/../../../designer/stack/compose.yaml"
# Services running a PocketMine image whose POCKETMINE_ARGS does not set the
# flag $2 to exactly one 0. ServerConfigGroup::getPropertyBool() casts the
# flag's string, so "false", "no" or a repeat all read as true.
not_off() {
  jq -r --arg flag "$2" '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select([.value.environment.POCKETMINE_ARGS // "" | splits("\\s+")
      | select(startswith($flag))] != [$flag + "=0"])
    | .key' <<<"$1"
}
uploaders() { not_off "$1" --auto-report.enabled; }
updaters() { not_off "$1" --auto-updater.enabled; }
reporters() { not_off "$1" --anonymous-statistics.enabled; }
designer="$(model "$DESIGNER")"
check "instance, instance-b and designer are the PocketMine services checked" \
  '[ "$(jq -r ".services | to_entries[] | select(.value.image | test(\"pocketmine\")) | .key" \
    <<<"$real$designer" | sort | tr "\n" " ")" = "designer instance instance-b " ]'
check "every PocketMine service passes --auto-report.enabled=0" \
  '[ -z "$(uploaders "$real")" ] && [ -z "$(uploaders "$designer")" ]'
check "--auto-report.enabled=false, which PocketMine reads as true, is caught" \
  '[ "$(uploaders "$(edited "/instance-b:/,\$s/--auto-report.enabled=0/--auto-report.enabled=false/")")" = instance-b ]'
check "a service without the flag is caught" \
  '[ "$(uploaders "$(edited "0,/--auto-report.enabled=0/{/--auto-report.enabled=0/d}")")" = instance ]'
check "every PocketMine service passes --auto-updater.enabled=0" \
  '[ -z "$(updaters "$real")" ] && [ -z "$(updaters "$designer")" ]'
check "--auto-updater.enabled=false, which PocketMine reads as true, is caught" \
  '[ "$(updaters "$(edited "/instance-b:/,\$s/--auto-updater.enabled=0/--auto-updater.enabled=false/")")" = instance-b ]'
check "a service without the update check flag is caught" \
  '[ "$(updaters "$(edited "0,/--auto-updater.enabled=0/{/--auto-updater.enabled=0/d}")")" = instance ]'
check "a repeated update check flag is caught" \
  '[ "$(updaters "$(edited "/^  instance-b:/,\$ {s/--auto-updater.enabled=0/&\n        --auto-updater.enabled=0/}")")" = instance-b ]'
check "every PocketMine service passes --anonymous-statistics.enabled=0" \
  '[ -z "$(reporters "$real")" ] && [ -z "$(reporters "$designer")" ]'
check "--anonymous-statistics.enabled=false, which PocketMine reads as true, is caught" \
  '[ "$(reporters "$(edited "/instance-b:/,\$s/--anonymous-statistics.enabled=0/--anonymous-statistics.enabled=false/")")" = instance-b ]'
check "a service without the usage report flag is caught" \
  '[ "$(reporters "$(edited "0,/--anonymous-statistics.enabled=0/{/--anonymous-statistics.enabled=0/d}")")" = instance ]'

printf '\n== mysql and both instances run bounded (riftal-infra#460)\n'
# Services whose resolved mem_limit, in bytes, and cpus are not 1G and 1 for
# mysql and 2G and 2 for each instance. `docker compose config` accepts a file
# with a limit deleted, so only this catches one going missing.
unbounded() {
  jq -r '.services as $s
    | {"mysql": ["1073741824", "1"], "instance": ["2147483648", "2"], "instance-b": ["2147483648", "2"]}
    | to_entries[]
    | select([($s[.key].mem_limit | tostring), ($s[.key].cpus | tostring)] != .value)
    | .key' <<<"$1"
}
check "mysql resolves 1073741824 bytes and 1 CPU, instance and instance-b 2147483648 and 2" \
  '[ -z "$(unbounded "$real")" ]'
check "instance-b without mem_limit is caught" \
  '[ "$(unbounded "$(edited "/^  instance-b:/,\$ {/mem_limit/d}")")" = instance-b ]'
check "instance with cpus 4 is caught" \
  '[ "$(unbounded "$(edited "0,/cpus: 2/s/cpus: 2/cpus: 4/")")" = instance ]'

printf '\n== PocketMine frees memory before its cap kills it (riftal-infra#1109)\n'
# PocketMine services whose POCKETMINE_ARGS do not set memory.global-limit to
# exactly one whole number of MiB from 1024 up to their mem_limit less 512 MiB.
# getopt() reads a repeated flag as an array, which (int) casts to 1, and reads
# only the =<value> form. Under 1024 the instance would sit in low memory
# through normal play, which peaked at 969 MiB.
unguarded() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | [.value.environment.POCKETMINE_ARGS // "" | splits("\\s+")
      | select(startswith("--memory.global-limit"))] as $flags
    | [$flags[] | capture("^--memory\\.global-limit=(?<mib>[1-9][0-9]*)$").mib | tonumber] as $mib
    | select(($flags | length) != 1 or ($mib | length) != 1 or $mib[0] < 1024
      or ($mib[0] + 512) * 1048576 > (.value.mem_limit // 0 | tonumber))
    | .key' <<<"$1"
}
check "instance and instance-b each set one memory.global-limit of 1024 MiB or more, 512 MiB under the cap" \
  '[ -z "$(unguarded "$real")" ] &&
    [ "$(jq -r "[.services[] | select(.image | test(\"pocketmine\"))] | length" <<<"$real")" = 2 ]'
check "instance-b without the flag is caught" \
  '[ "$(unguarded "$(edited "/^  instance-b:/,\$ {/--memory.global-limit=/d}")")" = instance-b ]'
check "a limit within 512 MiB of the cap is caught" \
  '[ "$(unguarded "$(edited "0,/--memory.global-limit=1536/s//--memory.global-limit=1537/")")" = instance ]'
check "a cap lowered under the limit is caught" \
  '[ "$(unguarded "$(edited "/^  instance-b:/,\$ {s/mem_limit: 2G/mem_limit: 1G/}")")" = instance-b ]'
check "a limit of 0, which turns it off, is caught" \
  '[ "$(unguarded "$(edited "0,/--memory.global-limit=1536/s//--memory.global-limit=0/")")" = instance ]'
check "a limit under normal play's peak is caught" \
  '[ "$(unguarded "$(edited "0,/--memory.global-limit=1536/s//--memory.global-limit=900/")")" = instance ]'
check "a repeated flag is caught" \
  '[ "$(unguarded "$(edited "/^  instance-b:/,\$ {s/--memory.global-limit=1536/&\n        --memory.global-limit=1536/}")")" = instance-b ]'

printf '\n== the rendered config points at this stack as the mines login (ADR 008)\n'
cp "$DIR/render-config.sh" "$DIR/RiftalMines.config.yml.template" "$work/"
rendered="$work/RiftalMines.config.yml"
TEMPLATE="$DIR/RiftalMines.config.yml.template"
check "rendering needs no password in the environment and writes the template as is" \
  'env -i PATH="$PATH" bash "$work/render-config.sh" "$rendered" && cmp -s "$TEMPLATE" "$rendered"'
db() { sed -n "s/^  $1: \"\(.*\)\"\$/\1/p" "${2:-$rendered}"; }
check "the rendered config logs in as the mines login, never root" \
  '[ "$(db username)" = mines ] && [ "$(grep -c "^ *username:" "$rendered")" = 1 ]'
check "the rendered config holds an empty password and no placeholder" \
  'grep -qx "  password: \"\"" "$rendered" && [ "$(grep -c "^ *password:" "$rendered")" = 1 ] && ! grep -q __ "$rendered"'
check "the host is the compose mysql service" \
  '[ "$(db host)" = mysql ] && jq -e ".services.mysql" <<<"$real" >/dev/null'
check "the schema is the one compose creates" \
  '[ "$(db schema)" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ]'
check "the registered world is the lumber spec's world" \
  'grep -q "^  $(jq -r .world "$SPEC"): \"worlds/$(jq -r .world "$SPEC").json\"\$" "$rendered"'
check "instance gets RIFTAL_DB_PASSWORD_MINES and never the root password, instance-b neither" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_MINES == \"$MINES_PW\"
    and .instance.environment.MYSQL_ROOT_PASSWORD == null
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_MINES == null
    and .[\"instance-b\"].environment.MYSQL_ROOT_PASSWORD == null" <<<"$real" >/dev/null'

printf '\n== start-instance.sh keeps what start-pocketmine does\n'
# Runs a copy of start-instance.sh with its absolute paths moved under a
# scratch root and php and wget stubbed, so nothing boots and nothing is
# fetched. $1 is the uid the ownership check treats as pocketmine; the rest
# are environment assignments. The shared /plugins starts with Cached.phar.
# With MINES set, RiftalMines.phar is built, contracts.phar sits at the top of
# /plugins as on the real stack, a config rendered by hand sits next to it, and
# the volume holds one an earlier boot rendered as root. With RANKS set,
# RiftalRanks.phar is built, with ECONOMY set, RiftalEconomy.phar, and with
# PLOTS set, RiftalPlots.phar, with GANGS set, RiftalGangs.phar, and with
# CELLS set, RiftalCells.phar, with EFFECTS set, RiftalEffects.phar, with
# RARES set, RiftalRares.phar, with WELCOME set, RiftalWelcome.phar, and with
# ENCHANTS set, RiftalEnchants.phar, with RIOTS set, RiftalRiots.phar, and with
# ANVIL set, RiftalAnvil.phar. With KEPT set, the volume holds a
# config.yml and one other file in the RiftalAnvil, RiftalEnchants and RiftalLogo
# data folders. With
# ITEMS set, RiftalItems.phar sits at the top of /plugins, and with UNSTAGED set
# its config is not beside the script.
ROOT_PW=rootPasswordFromAnEarlierBoot
boot() {
  local owner="$1" root="$work/boot"
  shift
  rm -rf "$root"
  mkdir -p "$root/plugins" "$root/data" "$root/pm" "$root/bin"
  : > "$root/plugins/Cached.phar"
  cp "$DIR/render-config.sh" "$DIR/RiftalMines.config.yml.template" "$DIR/RiftalRanks.config.yml" \
    "$DIR/RiftalEconomy.config.yml" "$DIR/RiftalPlots.config.yml" "$DIR/RiftalGangs.config.yml" \
    "$DIR/RiftalCells.config.yml" "$DIR/RiftalEffects.config.yml" "$DIR/RiftalRares.config.yml" \
    "$DIR/RiftalWelcome.config.yml" "$DIR/RiftalRiots.config.yml" "$root/"
  if [ -z "${UNSTAGED:-}" ]; then
    cp "$DIR/RiftalItems.config.yml" "$root/"
  fi
  if [ -n "${ITEMS:-}" ]; then
    : > "$root/plugins/RiftalItems.phar"
  fi
  if [ -n "${RARES:-}" ]; then
    : > "$root/RiftalRares.phar"
  fi
  if [ -n "${WELCOME:-}" ]; then
    : > "$root/RiftalWelcome.phar"
  fi
  if [ -n "${RIOTS:-}" ]; then
    : > "$root/RiftalRiots.phar"
  fi
  if [ -n "${ANVIL:-}" ]; then
    : > "$root/RiftalAnvil.phar"
  fi
  if [ -n "${MINES:-}" ]; then
    : > "$root/RiftalMines.phar"
    : > "$root/plugins/contracts.phar"
    mkdir -p "$root/data/plugin_data/RiftalMines"
    printf 'database:\n  username: "root"\n  password: "%s"\n' "$ROOT_PW" |
      tee "$root/RiftalMines.config.yml" > "$root/data/plugin_data/RiftalMines/config.yml"
  fi
  if [ -n "${RANKS:-}" ]; then
    : > "$root/RiftalRanks.phar"
  fi
  if [ -n "${ECONOMY:-}" ]; then
    : > "$root/RiftalEconomy.phar"
  fi
  if [ -n "${PLOTS:-}" ]; then
    : > "$root/RiftalPlots.phar"
  fi
  if [ -n "${GANGS:-}" ]; then
    : > "$root/RiftalGangs.phar"
  fi
  if [ -n "${CELLS:-}" ]; then
    : > "$root/RiftalCells.phar"
  fi
  if [ -n "${EFFECTS:-}" ]; then
    : > "$root/RiftalEffects.phar"
  fi
  if [ -n "${ENCHANTS:-}" ]; then
    : > "$root/RiftalEnchants.phar"
  fi
  if [ -n "${KEPT:-}" ]; then
    for kept in RiftalAnvil RiftalEnchants RiftalLogo; do
      mkdir -p "$root/data/plugin_data/$kept"
      printf 'enchants: {}\n' > "$root/data/plugin_data/$kept/config.yml"
      : > "$root/data/plugin_data/$kept/other"
    done
  fi
  if [ -n "${LOGO:-}" ]; then
    : > "$root/RiftalLogo.phar"
  fi
  cp -R "$DIR/../resource_packs" "$root/plugins/"
  # One byte past the last committed pack of the stack, which staging must
  # refuse.
  if [ -n "${TAMPER:-}" ]; then
    printf x >> "$root/plugins/resource_packs/riftal_effects_RP.mcpack"
  fi
  # The packs and yml an earlier boot with them on left on the volume.
  if [ -n "${STALE:-}" ]; then
    mkdir -p "$root/data/resource_packs"
    : > "$root/data/resource_packs/bbstudio_RP.mcpack"
    : > "$root/data/resource_packs/riftal_effects_RP.mcpack"
    : > "$root/data/resource_packs/riftal_items_RP.mcpack"
    : > "$root/data/resource_packs/resource_packs.yml"
  fi
  # A source folder DevTools would load, and two it would refuse.
  if [ -n "${FOLDERS:-}" ]; then
    mkdir -p "$root/plugins/Folder/src" "$root/plugins/NoSrc" "$root/plugins/NoManifest/src"
    : > "$root/plugins/Folder/plugin.yml"
    : > "$root/plugins/Folder/src/Main.php"
    : > "$root/plugins/NoSrc/plugin.yml"
  fi
  sed -e "s#/plugins#$root/plugins#g; s#/data#$root/data#g" \
    -e "s#/opt/pocketmine#$root/pm#g; s#-user pocketmine#-user $owner#g" \
    "$DIR/start-instance.sh" > "$root/start-instance.sh"
  cat > "$root/bin/php" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$root/args"
for a; do case "\$a" in --plugins=*) ls "\${a#--plugins=}" > "$root/roster" ;; esac; done
EOF
  cat > "$root/bin/wget" <<EOF
#!/bin/bash
printf '%s\n' "\$3" >> "$root/fetched"
: > "\$2"
EOF
  chmod +x "$root/bin/php" "$root/bin/wget"
  env -i HOME="$work" PATH="$root/bin:$PATH" TMPDIR="$root" "$@" \
    bash "$root/start-instance.sh" > "$root/out" 2>&1 < /dev/null \
    && [ -s "$root/args" ]
}
me="$(id -u)"
b="$work/boot"
check "POCKETMINE_ANSI=1 passes --enable-ansi" \
  'boot "$me" POCKETMINE_ANSI=1 && grep -qx -- --enable-ansi "$b/args"'
check "POCKETMINE_ANSI=0, and auto off a TTY, leave ANSI off" \
  'boot "$me" POCKETMINE_ANSI=0 && ! grep -q ansi "$b/args" && boot "$me" && ! grep -q ansi "$b/args"'
check "POCKETMINE_PLUGINS fetches each missing plugin at its version into the roster" \
  'boot "$me" POCKETMINE_PLUGINS="Foo:1.2 Bar Cached" &&
    [ "$(cat "$b/fetched")" = "$(printf "%s\n" https://poggit.pmmp.io/get/Foo/1.2 https://poggit.pmmp.io/get/Bar/)" ] &&
    [ "$(cat "$b/roster")" = "$(printf "%s\n" Bar.phar Cached.phar Foo.phar)" ]'
check "a POCKETMINE_PLUGINS spread over two lines fetches from both" \
  'boot "$me" POCKETMINE_PLUGINS="$(printf "Foo\nBar")" &&
    [ "$(cat "$b/roster")" = "$(printf "%s\n" Bar.phar Cached.phar Foo.phar)" ]'
check "instance's POCKETMINE_ARGS reaches php with auto-report, the update check and the usage report off" \
  'boot "$me" POCKETMINE_ARGS="$(jq -r .services.instance.environment.POCKETMINE_ARGS <<<"$real")" &&
    grep -qx -- --auto-report.enabled=0 "$b/args" &&
    [ "$(grep -e "^--auto-updater\.enabled" "$b/args")" = --auto-updater.enabled=0 ] &&
    [ "$(grep -e "^--anonymous-statistics\.enabled" "$b/args")" = --anonymous-statistics.enabled=0 ]'
check "php gets --data at the rewritten /data" \
  'boot "$me" && grep -qx -- "--data=$b/data" "$b/args"'
# The roster is a mktemp -d the script never removes, since exec hands the
# process to php. Made anywhere but under the scratch root, every boot here
# would leave one behind.
check "the roster is made under the scratch root, so no boot leaves one in /tmp" \
  'boot "$me" && roster="$(sed -n "s/^--plugins=//p" "$b/args")" && [[ "$roster" == "$b"/* ]]'
check "an unset POCKETMINE_ARGS boots, as it does under start-pocketmine" \
  'boot "$me" && ! grep -q unbound "$b/out"'
check "POCKETMINE_PLUGINS writes nothing into the shared /plugins" \
  'boot "$me" POCKETMINE_PLUGINS="Foo Bar" && [ "$(ls "$b/plugins")" = "$(printf "%s\n" Cached.phar resource_packs)" ]'
check "a file in /plugins not owned by pocketmine is warned about" \
  'boot "$((me + 1))" && grep -q "=== WARNING ===" "$b/out" && grep -q "Cached.phar" "$b/out"'
check "no ownership warning when pocketmine owns everything" \
  'boot "$me" && ! grep -q WARNING "$b/out"'
check "a source folder at the top of /plugins joins the roster with its src (riftal-infra#274)" \
  'FOLDERS=1 boot "$me" && [ "$(cat "$b/roster")" = "$(printf "%s\n" Cached.phar Folder)" ] &&
    [ -f "$(sed -n "s/^--plugins=//p" "$b/args")/Folder/src/Main.php" ]'
check "a folder without plugin.yml or src, as instance-only is, stays out of the roster" \
  'FOLDERS=1 boot "$me" && ! grep -qE "NoSrc|NoManifest" "$b/roster"'

printf '\n== RiftalMines logs in as mines, its password only in the environment (riftal-infra#246)\n'
mines_config="$b/data/plugin_data/RiftalMines/config.yml"
# Files under the volume holding either password.
leaked() { grep -rlF -e "$MINES_PW" -e "$ROOT_PW" "$b/data" || true; }
check "the template replaces the root config on the volume, not the hand-rendered copy" \
  'MINES=1 boot "$me" RIFTAL_DB_PASSWORD_MINES="$MINES_PW" &&
    cmp -s "$TEMPLATE" "$mines_config" && grep -qx RiftalMines.phar "$b/roster" &&
    grep -qx contracts.phar "$b/roster"'
check "after that boot no file on the volume holds the mines or the root password" \
  'MINES=1 boot "$me" RIFTAL_DB_PASSWORD_MINES="$MINES_PW" && [ -z "$(leaked)" ]'
check "a password left on the volume is caught" \
  'printf "%s\n" "$MINES_PW" > "$b/data/stray" && [ "$(leaked)" = "$b/data/stray" ]'
check "an unset RIFTAL_DB_PASSWORD_MINES stops the boot before php, naming it, root password or not" \
  '! MINES=1 boot "$me" MYSQL_ROOT_PASSWORD="$ROOT_PW" && [ ! -e "$b/args" ] &&
    grep -q "RIFTAL_DB_PASSWORD_MINES is not set" "$b/out"'

printf '\n== RiftalRanks connects as the ranks login, its password only in the environment (riftal-infra#558)\n'
RANKS_CONFIG="$DIR/RiftalRanks.config.yml"
ranks_on_volume="$b/data/plugin_data/RiftalRanks/config.yml"
check "the ranks config names the compose mysql, its schema and the ranks login, with no password" \
  '[ "$(db host "$RANKS_CONFIG")" = mysql ] && [ "$(db username "$RANKS_CONFIG")" = ranks ] &&
    [ "$(db schema "$RANKS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$RANKS_CONFIG"'
check "instance gets RIFTAL_DB_PASSWORD_RANKS from images/.env and instance-b gets none" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_RANKS == \"$RANKS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_RANKS == null" <<<"$real" >/dev/null'
check "with RiftalRanks.phar built, the tracked config lands on the volume and the phar joins the roster" \
  'RANKS=1 boot "$me" RIFTAL_DB_PASSWORD_RANKS="$RANKS_PW" &&
    cmp -s "$RANKS_CONFIG" "$ranks_on_volume" && grep -qx RiftalRanks.phar "$b/roster"'
check "with RiftalRanks.phar built, an unset RIFTAL_DB_PASSWORD_RANKS stops the boot before php, naming it" \
  '! RANKS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_RANKS is not set" "$b/out"'
check "without RiftalRanks.phar, no ranks config lands and no ranks password is needed" \
  'boot "$me" && [ ! -e "$ranks_on_volume" ] && ! grep -q RiftalRanks "$b/roster"'

printf '\n== RiftalGangs connects as the gangs login, its password only in the environment (riftal-infra#697)\n'
GANGS_CONFIG="$DIR/RiftalGangs.config.yml"
gangs_on_volume="$b/data/plugin_data/RiftalGangs/config.yml"
check "the gangs config names the compose mysql, its schema and the gangs login, with no password" \
  '[ "$(db host "$GANGS_CONFIG")" = mysql ] && [ "$(db username "$GANGS_CONFIG")" = gangs ] &&
    [ "$(db schema "$GANGS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$GANGS_CONFIG"'
check "instance gets RIFTAL_DB_PASSWORD_GANGS from images/.env and instance-b gets none" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_GANGS == \"$GANGS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_GANGS == null" <<<"$real" >/dev/null'
check "with RiftalGangs.phar built, the tracked config lands on the volume and the phar joins the roster" \
  'GANGS=1 boot "$me" RIFTAL_DB_PASSWORD_GANGS="$GANGS_PW" &&
    cmp -s "$GANGS_CONFIG" "$gangs_on_volume" && grep -qx RiftalGangs.phar "$b/roster"'
check "with RiftalGangs.phar built, an unset RIFTAL_DB_PASSWORD_GANGS stops the boot before php, naming it" \
  '! GANGS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_GANGS is not set" "$b/out"'

printf '\n== RiftalCells connects as the cells login, its password only in the environment (riftal-infra#1545)\n'
CELLS_CONFIG="$DIR/RiftalCells.config.yml"
cells_on_volume="$b/data/plugin_data/RiftalCells/config.yml"
check "the cells config names the compose mysql, its schema and the cells login, with no password" \
  '[ "$(db host "$CELLS_CONFIG")" = mysql ] && [ "$(db username "$CELLS_CONFIG")" = cells ] &&
    [ "$(db schema "$CELLS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$CELLS_CONFIG"'
check "instance gets RIFTAL_DB_PASSWORD_CELLS from images/.env and instance-b gets none" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_CELLS == \"$CELLS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_CELLS == null" <<<"$real" >/dev/null'
check "with RiftalCells.phar built, the tracked config lands on the volume with no password and the phar joins the roster" \
  'CELLS=1 boot "$me" RIFTAL_DB_PASSWORD_CELLS="$CELLS_PW" && grep -qx RiftalCells.phar "$b/roster" &&
    cmp -s "$CELLS_CONFIG" "$cells_on_volume" && ! grep -rqF "$CELLS_PW" "$b/data"'
check "with RiftalCells.phar built, an unset RIFTAL_DB_PASSWORD_CELLS stops the boot before php, naming it" \
  '! CELLS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_CELLS is not set" "$b/out"'
check "without RiftalCells.phar, no cells config lands and no cells password is needed" \
  'boot "$me" && [ ! -e "$cells_on_volume" ] && ! grep -q RiftalCells "$b/roster"'

printf '\n== RiftalEffects connects as the effects login on both instances (riftal-infra#1539)\n'
EFFECTS_CONFIG="$DIR/RiftalEffects.config.yml"
effects_on_volume="$b/data/plugin_data/RiftalEffects/config.yml"
# database is the one top-level key, so every other follows the phar's.
check "the effects config is a database section alone, naming the compose mysql, its schema and the effects login, with no password" \
  '[ "$(grep -E "^[^[:space:]#]" "$EFFECTS_CONFIG")" = "database:" ] &&
    [ "$(db host "$EFFECTS_CONFIG")" = mysql ] && [ "$(db username "$EFFECTS_CONFIG")" = effects ] &&
    [ "$(db schema "$EFFECTS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$EFFECTS_CONFIG"'
check "instance and instance-b get RIFTAL_DB_PASSWORD_EFFECTS from images/.env" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_EFFECTS == \"$EFFECTS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_EFFECTS == \"$EFFECTS_PW\"" <<<"$real" >/dev/null'
check "with RiftalEffects.phar built, the tracked config lands on the volume with no password and the phar joins the roster" \
  'EFFECTS=1 boot "$me" RIFTAL_DB_PASSWORD_EFFECTS="$EFFECTS_PW" && grep -qx RiftalEffects.phar "$b/roster" &&
    cmp -s "$EFFECTS_CONFIG" "$effects_on_volume" && ! grep -rqF "$EFFECTS_PW" "$b/data"'
check "with RiftalEffects.phar built, an unset RIFTAL_DB_PASSWORD_EFFECTS stops the boot before php, naming it" \
  '! EFFECTS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_EFFECTS is not set" "$b/out"'
check "without RiftalEffects.phar, no effects config lands and no effects password is needed" \
  'boot "$me" && [ ! -e "$effects_on_volume" ] && ! grep -q RiftalEffects "$b/roster"'

printf '\n== RiftalRiots, RiftalRares and RiftalWelcome load on `instance` alone, each as its own login (riftal-infra#1662, #1714)\n'
# Whether config $1 holds the database section of login $2, with the compose
# mysql, its schema, an empty password and only the six keys the plugins read,
# and exactly the top-level lines in $3 besides.
pit_config_ok() {
  [ "$(grep -E "^[^[:space:]#]" "$1")" = "$3" ] &&
    [ "$(db host "$1")" = mysql ] && [ "$(db username "$1")" = "$2" ] &&
    [ "$(db schema "$1")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx '  password: ""' "$1" &&
    [ "$(sed -n '/^database:/,/^[^[:space:]#]/{/^[[:space:]]/p;}' "$1" | sed 's/^ *\([a-z-]*\):.*/\1/' | tr '\n' ' ')" = "host schema username password port worker-limit " ]
}
WELCOME_CONFIG="$DIR/RiftalWelcome.config.yml"
# welcome's one setting beside database; the plugin's own copy supplies the rest.
welcome_top="$(printf 'database:\nmenu-screen: true')"
for pit_plugin in Riots:RIOTS Rares:RARES Welcome:WELCOME; do
  name="Riftal${pit_plugin%%:*}"
  flag="${pit_plugin#*:}"
  login="${flag,,}"
  password="${flag}_PW"
  config="$DIR/$name.config.yml"
  on_volume="$b/data/plugin_data/$name/config.yml"
  top=database:
  [ "$name" = RiftalWelcome ] && top="$welcome_top"
  check "the $login config is a database section naming the compose mysql, its schema and the $login login, with no password, and no other top-level line than $(printf '%s' "$top" | tr '\n' ' ')" \
    'pit_config_ok "$config" "$login" "$top"'
  check "instance gets RIFTAL_DB_PASSWORD_$flag from images/.env and instance-b gets none" \
    'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_$flag == \"${!password}\"
      and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_$flag == null" <<<"$real" >/dev/null'
  check "with $name.phar built, the tracked config lands on the volume with no password and the phar joins the roster" \
    'declare -x "$flag=1" && boot "$me" "RIFTAL_DB_PASSWORD_$flag=${!password}" && grep -qx "$name.phar" "$b/roster" &&
      cmp -s "$config" "$on_volume" && ! grep -rqF "${!password}" "$b/data"'
  check "with $name.phar built, an unset RIFTAL_DB_PASSWORD_$flag stops the boot before php, naming it" \
    'declare -x "$flag=1" && ! boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_$flag is not set" "$b/out"'
  check "without $name.phar, no $login config lands and no $login password is needed" \
    'boot "$me" && [ ! -e "$on_volume" ] && ! grep -q "$name" "$b/roster"'
done

welcome_mutated="$work/welcome-mutated.yml"
check "a welcome config holding a password is caught" \
  'sed "s/^  password: \"\"\$/  password: \"x\"/" "$WELCOME_CONFIG" > "$welcome_mutated" &&
    pit_config_ok "$WELCOME_CONFIG" welcome "$welcome_top" && ! pit_config_ok "$welcome_mutated" welcome "$welcome_top"'
check "a welcome config naming another host is caught" \
  'sed "s/^  host: \"mysql\"\$/  host: \"elsewhere\"/" "$WELCOME_CONFIG" > "$welcome_mutated" &&
    ! pit_config_ok "$welcome_mutated" welcome "$welcome_top"'
check "a welcome config holding another top-level key, or another database key, is caught" \
  '{ cat "$WELCOME_CONFIG"; printf "menu:\n  title: x\n"; } > "$welcome_mutated" &&
    ! pit_config_ok "$welcome_mutated" welcome "$welcome_top" &&
    awk "{ print } /^  port: 3306\$/ { print \"  extra: 1\" }" "$WELCOME_CONFIG" > "$welcome_mutated" &&
    ! cmp -s "$WELCOME_CONFIG" "$welcome_mutated" &&
    ! pit_config_ok "$welcome_mutated" welcome "$welcome_top"'

printf '\n== RiftalEnchants joins the roster when built, with no login (riftal-infra#1665)\n'
check "with RiftalEnchants.phar built it joins the roster and needs no password" \
  'ENCHANTS=1 boot "$me" && grep -qx RiftalEnchants.phar "$b/roster"'
check "without RiftalEnchants.phar the roster has no enchants and the boot still reaches php" \
  'boot "$me" && ! grep -q RiftalEnchants "$b/roster"'
check "no config.yml of RiftalEnchants, RiftalAnvil or RiftalLogo on the volume survives a start" \
  'KEPT=1 ENCHANTS=1 boot "$me" && [ ! -e "$b/data/plugin_data/RiftalEnchants/config.yml" ] &&
    [ ! -e "$b/data/plugin_data/RiftalAnvil/config.yml" ] && [ ! -e "$b/data/plugin_data/RiftalLogo/config.yml" ]'
check "every other file in those three data folders is kept" \
  '[ -e "$b/data/plugin_data/RiftalEnchants/other" ] && [ -e "$b/data/plugin_data/RiftalAnvil/other" ] && [ -e "$b/data/plugin_data/RiftalLogo/other" ]'

printf '\n== RiftalAnvil joins the roster when built, with no login (riftal-infra#1714)\n'
check "with RiftalAnvil.phar built it joins the roster and needs no password" \
  'ANVIL=1 boot "$me" && grep -qx RiftalAnvil.phar "$b/roster"'
check "without RiftalAnvil.phar the roster has no anvil and the boot still reaches php" \
  'boot "$me" && ! grep -q RiftalAnvil "$b/roster"'

printf '\n== RiftalLogo joins the roster when built and is absent otherwise (riftal-infra#1534)\n'
check "with RiftalLogo.phar built it joins the roster" \
  'LOGO=1 boot "$me" && grep -qx RiftalLogo.phar "$b/roster"'
check "without RiftalLogo.phar the roster has no logo and the boot still reaches php" \
  'boot "$me" && ! grep -q RiftalLogo "$b/roster"'

printf '\n== RIFTAL_RESOURCE_PACK stages and forces the packs, or leaves none (riftal-infra#1534, #1538)\n'
packs="$DIR/../resource_packs"
check "with RIFTAL_RESOURCE_PACK=on the data folder holds every pack and the forcing yml byte for byte" \
  'boot "$me" RIFTAL_RESOURCE_PACK=on &&
    cmp -s "$packs/bbstudio_RP.mcpack" "$b/data/resource_packs/bbstudio_RP.mcpack" &&
    cmp -s "$packs/riftal_effects_RP.mcpack" "$b/data/resource_packs/riftal_effects_RP.mcpack" &&
    cmp -s "$packs/riftal_items_RP.mcpack" "$b/data/resource_packs/riftal_items_RP.mcpack" &&
    cmp -s "$packs/resource_packs.yml" "$b/data/resource_packs/resource_packs.yml"'
check "with RIFTAL_RESOURCE_PACK unset or off no resource_packs folder is made" \
  'boot "$me" && [ ! -e "$b/data/resource_packs" ] &&
    boot "$me" RIFTAL_RESOURCE_PACK=off && [ ! -e "$b/data/resource_packs" ]'
check "with RIFTAL_RESOURCE_PACK off the packs and yml an earlier boot staged are removed" \
  'STALE=1 boot "$me" RIFTAL_RESOURCE_PACK=off &&
    [ ! -e "$b/data/resource_packs/resource_packs.yml" ] && [ ! -e "$b/data/resource_packs/bbstudio_RP.mcpack" ] &&
    [ ! -e "$b/data/resource_packs/riftal_effects_RP.mcpack" ] &&
    [ ! -e "$b/data/resource_packs/riftal_items_RP.mcpack" ]'
check "RIFTAL_RESOURCE_PACK=yes stops the boot before php, naming the variable" \
  '! boot "$me" RIFTAL_RESOURCE_PACK=yes && [ ! -e "$b/args" ] && grep -q "RIFTAL_RESOURCE_PACK is \"yes\"" "$b/out"'
check "with RIFTAL_RESOURCE_PACK=on a pack that differs from its sha256 stops the boot before php" \
  '! TAMPER=1 boot "$me" RIFTAL_RESOURCE_PACK=on && [ ! -e "$b/args" ] &&
    grep -q "differs from riftal_effects_RP.mcpack.sha256" "$b/out"'

printf '\n== RiftalEconomy connects as the economy login, its password only in the environment (riftal-infra#887)\n'
ECONOMY_CONFIG="$DIR/RiftalEconomy.config.yml"
economy_on_volume="$b/data/plugin_data/RiftalEconomy/config.yml"
check "the economy config names the compose mysql, its schema and the economy login, with no password" \
  '[ "$(db host "$ECONOMY_CONFIG")" = mysql ] && [ "$(db username "$ECONOMY_CONFIG")" = economy ] &&
    [ "$(db schema "$ECONOMY_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$ECONOMY_CONFIG"'
check "instance and instance-b get RIFTAL_DB_PASSWORD_ECONOMY from images/.env (riftal-infra#348)" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_ECONOMY == \"$ECONOMY_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_ECONOMY == \"$ECONOMY_PW\"" <<<"$real" >/dev/null'
check "with RiftalEconomy.phar built, the tracked config lands on the volume and the phar joins the roster" \
  'ECONOMY=1 boot "$me" RIFTAL_DB_PASSWORD_ECONOMY="$ECONOMY_PW" &&
    cmp -s "$ECONOMY_CONFIG" "$economy_on_volume" && grep -qx RiftalEconomy.phar "$b/roster"'
check "with RiftalEconomy.phar built, an unset RIFTAL_DB_PASSWORD_ECONOMY stops the boot before php, naming it" \
  '! ECONOMY=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_ECONOMY is not set" "$b/out"'
check "without RiftalEconomy.phar, no economy config lands and no economy password is needed" \
  'boot "$me" && [ ! -e "$economy_on_volume" ] && ! grep -q RiftalEconomy "$b/roster"'

printf '\n== RiftalPlots connects as the plots login, its password only in the environment (riftal-infra#345)\n'
PLOTS_CONFIG="$DIR/RiftalPlots.config.yml"
plots_on_volume="$b/data/plugin_data/RiftalPlots/config.yml"
check "the plots config names the compose mysql, its schema and the plots login, with no password" \
  '[ "$(db host "$PLOTS_CONFIG")" = mysql ] && [ "$(db username "$PLOTS_CONFIG")" = plots ] &&
    [ "$(db schema "$PLOTS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$PLOTS_CONFIG"'
check "instance and instance-b get RIFTAL_DB_PASSWORD_PLOTS from images/.env" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_PLOTS == \"$PLOTS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_PLOTS == \"$PLOTS_PW\"" <<<"$real" >/dev/null'
check "with RiftalPlots.phar built, the tracked config lands on the volume with no password and the phar joins the roster" \
  'PLOTS=1 boot "$me" RIFTAL_DB_PASSWORD_PLOTS="$PLOTS_PW" && grep -qx RiftalPlots.phar "$b/roster" &&
    cmp -s "$PLOTS_CONFIG" "$plots_on_volume" && ! grep -rqF "$PLOTS_PW" "$b/data"'
check "with RiftalPlots.phar built, an unset RIFTAL_DB_PASSWORD_PLOTS stops the boot before php, naming it" \
  '! PLOTS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_PLOTS is not set" "$b/out"'
check "without RiftalPlots.phar, no plots config lands and no plots password is needed" \
  'boot "$me" && [ ! -e "$plots_on_volume" ] && ! grep -q RiftalPlots "$b/roster"'

printf '\n== RiftalItems connects as the items login, its password only in the environment (riftal-infra#1678)\n'
ITEMS_CONFIG="$DIR/RiftalItems.config.yml"
items_on_volume="$b/data/plugin_data/RiftalItems/config.yml"
check "the items config names the compose mysql, its schema and the items login, with no password" \
  '[ "$(db host "$ITEMS_CONFIG")" = mysql ] && [ "$(db username "$ITEMS_CONFIG")" = items ] &&
    [ "$(db schema "$ITEMS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$ITEMS_CONFIG"'
check "instance and instance-b get RIFTAL_DB_PASSWORD_ITEMS from images/.env and no other service does" \
  'jq -e ".services | .instance.environment.RIFTAL_DB_PASSWORD_ITEMS == \"$ITEMS_PW\"
    and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_ITEMS == \"$ITEMS_PW\"
    and ([.[] | select(.environment.RIFTAL_DB_PASSWORD_ITEMS != null)] | length == 2)" <<<"$real" >/dev/null'
check "with RiftalItems.phar at the top of /plugins, the tracked config lands on the volume with no password" \
  'ITEMS=1 boot "$me" RIFTAL_DB_PASSWORD_ITEMS="$ITEMS_PW" && grep -qx RiftalItems.phar "$b/roster" &&
    cmp -s "$ITEMS_CONFIG" "$items_on_volume" && ! grep -rqF "$ITEMS_PW" "$b/data"'
check "with RiftalItems.phar built, an unset RIFTAL_DB_PASSWORD_ITEMS stops the boot before php, naming it" \
  '! ITEMS=1 boot "$me" && [ ! -e "$b/args" ] && grep -q "RIFTAL_DB_PASSWORD_ITEMS is not set" "$b/out"'
check "with no items config beside the script, as in a rig's staged copy, the boot writes none and needs no password" \
  'ITEMS=1 UNSTAGED=1 boot "$me" && [ ! -e "$items_on_volume" ]'

printf '\n== RiftalAccounts loads on every instance as the accounts login (riftal-infra#465)\n'
ACCOUNTS_CONFIG="$DIR/../RiftalAccounts.config.yml"
check "the accounts config names the compose mysql, its schema and the accounts login, with no password" \
  '[ "$(db host "$ACCOUNTS_CONFIG")" = mysql ] && [ "$(db username "$ACCOUNTS_CONFIG")" = accounts ] &&
    [ "$(db schema "$ACCOUNTS_CONFIG")" = "$(jq -r .services.mysql.environment.MYSQL_DATABASE <<<"$real")" ] &&
    grep -qx "  password: \"\"" "$ACCOUNTS_CONFIG"'
# Holds when instance and instance-b get the password from images/.env and no
# other service gets it.
password_to_both=".services | .instance.environment.RIFTAL_DB_PASSWORD_ACCOUNTS == \"$ACCOUNTS_PW\"
  and .[\"instance-b\"].environment.RIFTAL_DB_PASSWORD_ACCOUNTS == \"$ACCOUNTS_PW\"
  and ([.[] | select(.environment.RIFTAL_DB_PASSWORD_ACCOUNTS != null)] | length == 2)"
check "instance and instance-b get RIFTAL_DB_PASSWORD_ACCOUNTS from images/.env and no other service does" \
  'jq -e "$password_to_both" <<<"$real" >/dev/null'
check "an instance-b without the password is caught" \
  '! jq -e "$password_to_both" <<<"$(edited "/instance-b:/,\$ {/RIFTAL_DB_PASSWORD_ACCOUNTS:/d}")" >/dev/null'
# PocketMine services whose command does not hand over to require-accounts.sh
# ahead of the script that starts PocketMine.
unaccounted() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select((.value.command | index(["bash", "/plugins/require-accounts.sh"])) as $at
      | $at == null or $at + 2 >= (.value.command | length))
    | .key' <<<"$1"
}
check "instance and instance-b both run require-accounts.sh before their start script" \
  '[ -z "$(unaccounted "$real")" ]'
check "an instance-b that skips it is caught" \
  '[ "$(unaccounted "$(edited "s#\"bash\", \"/plugins/require-accounts.sh\", ##")")" = instance-b ]'

# Runs a copy of require-accounts.sh with /plugins and /data moved under a
# scratch root, handing over to a printf. /plugins holds RiftalCustody.phar,
# the accounts config and each path in $1; the rest are environment
# assignments.
accounts() {
  local root="$work/accounts" phar
  rm -rf "$root"
  mkdir -p "$root/plugins/instance-only" "$root/data"
  printf phar > "$root/plugins/RiftalCustody.phar"
  cp "$ACCOUNTS_CONFIG" "$root/plugins/"
  for phar in $1; do printf phar > "$root/plugins/$phar"; done
  shift
  sed -e "s#/plugins#$root/plugins#g; s#/data#$root/data#g" "$DIR/../require-accounts.sh" > "$root/require.sh"
  env -i PATH="$PATH" "$@" bash "$root/require.sh" printf '%s|' a "b c" > "$root/out" 2>&1
}
a="$work/accounts"
both="RiftalAccounts.phar contracts.phar"
check "with both phars and the password, the config lands on the volume and the start command runs intact" \
  'accounts "$both" RIFTAL_DB_PASSWORD_ACCOUNTS="$ACCOUNTS_PW" &&
    cmp -s "$ACCOUNTS_CONFIG" "$a/data/plugin_data/RiftalAccounts/config.yml" && [ "$(cat "$a/out")" = "a|b c|" ]'
check "an unset RIFTAL_DB_PASSWORD_ACCOUNTS stops the boot before the start command, naming it" \
  '! accounts "$both" && ! grep -q "a|" "$a/out" && grep -q "RIFTAL_DB_PASSWORD_ACCOUNTS is not set" "$a/out"'
check "no contracts.phar stops the boot before the start command, naming it" \
  '! accounts RiftalAccounts.phar RIFTAL_DB_PASSWORD_ACCOUNTS="$ACCOUNTS_PW" && ! grep -q "a|" "$a/out" &&
    grep -qF "plugins/contracts.phar is not built" "$a/out"'
check "RiftalMines in instance-only without contracts.phar stops the boot before the start command, naming it" \
  '! accounts "RiftalAccounts.phar instance-only/RiftalMines.phar" RIFTAL_DB_PASSWORD_ACCOUNTS="$ACCOUNTS_PW" &&
    ! grep -q "a|" "$a/out" && grep -qF "plugins/contracts.phar is not built" "$a/out"'
check "RiftalMines in instance-only without RiftalAccounts.phar stops the boot before the start command, naming it" \
  '! accounts "contracts.phar instance-only/RiftalMines.phar" RIFTAL_DB_PASSWORD_ACCOUNTS="$ACCOUNTS_PW" &&
    ! grep -q "a|" "$a/out" && grep -qF "plugins/RiftalAccounts.phar is not built" "$a/out"'
check "instance-b's roster, RiftalCustody alone at the top of /plugins, stops the boot before the start command, naming RiftalAccounts.phar" \
  '! accounts "" RIFTAL_DB_PASSWORD_ACCOUNTS="$ACCOUNTS_PW" && ! grep -q "a|" "$a/out" &&
    grep -qF "plugins/RiftalAccounts.phar is not built" "$a/out" && [ ! -e "$a/data/plugin_data" ]'

printf '\n== the world index reaches every plugin that reads it (riftal-infra#293)\n'
INDEX="$DIR/../../../designer/world_index.json"
# PocketMine services in images/compose.yaml that do not run the delivery
# script straight after boot-gate.sh or do not get the designer index
# mounted read-only for it.
undelivered() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select((.value.command[2:4] != ["bash", "/plugins/deliver-world-index.sh"])
      or (any(.value.volumes[]?; .target == "/etc/riftal/world_index.json"
        and (.source | endswith("designer/world_index.json")) and .read_only) | not))
    | .key' <<<"$1"
}
check "instance and instance-b both run the delivery with the designer index mounted" \
  '[ -z "$(undelivered "$real")" ] &&
    [ "$(jq -c ".services.instance.command[-2:]" <<<"$real")" = "[\"bash\",\"/plugins/instance-only/start-instance.sh\"]" ] &&
    [ "$(jq -c ".services[\"instance-b\"].command[-2:]" <<<"$real")" = "[\"bash\",\"/plugins/instance-b/start.sh\"]" ]'
check "an instance without the index mounted is caught" \
  '[ "$(undelivered "$(edited "0,/world_index.json:ro/{/world_index.json:ro/d}")")" = instance ]'

# Runs a copy of deliver-world-index.sh with /etc/riftal and /data moved under
# a scratch root; $1 is the index to mount ("" for none), the rest the command
# it hands over to. A stale index already sits in RiftalRanks' folder.
deliver() {
  local src="$1" root="$work/deliver"
  shift
  rm -rf "$root"
  mkdir -p "$root/etc" "$root/data/plugin_data/RiftalRanks"
  printf '{}' > "$root/data/plugin_data/RiftalRanks/world_index.json"
  if [ -n "$src" ]; then cp "$src" "$root/etc/world_index.json"; fi
  sed -e "s#/etc/riftal#$root/etc#g; s#/data#$root/data#g" \
    "$DIR/../deliver-world-index.sh" > "$root/deliver.sh"
  bash "$root/deliver.sh" "$@" > "$root/out" 2>&1
}
d="$work/deliver/data/plugin_data"
check "RiftalRanks, RiftalRiots, RiftalEconomy, RiftalMines, RiftalGangs, RiftalPlots and RiftalWelcome each get the designer index byte for byte, stale copy replaced" \
  'deliver "$INDEX" true && cmp -s "$INDEX" "$d/RiftalRanks/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalRiots/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalEconomy/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalMines/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalGangs/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalPlots/world_index.json" &&
    cmp -s "$INDEX" "$d/RiftalWelcome/world_index.json"'
check "the copies belong to the uid the script runs as, uid 1000 in the image" \
  'deliver "$INDEX" true && [ -f "$d/RiftalRiots/world_index.json" ] && [ -z "$(find "$d" ! -user "$me")" ]'
check "the start command runs after delivery with its arguments intact" \
  'deliver "$INDEX" printf "%s|" a "b c" && [ "$(cat "$work/deliver/out")" = "a|b c|" ]'
# cp's own error on a missing index also names the path, so only the guard's
# "is not mounted" tells the guard apart from cp failing under set -e.
check "a missing index stops the boot before the start command, saying it is not mounted" \
  '! deliver "" printf started && ! grep -q started "$work/deliver/out" &&
    grep -q "etc/world_index.json is not mounted;" "$work/deliver/out"'

printf '\n== the pit index and mine sets are mounted and delivered on both instances (riftal-infra#1507)\n'
# PocketMine services in images/compose.yaml that do not run the pit delivery
# straight after the world index delivery or do not get designer/pit mounted
# read-only for it.
unpitted() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select((.value.command[4:6] != ["bash", "/plugins/deliver-pit-index.sh"])
      or (any(.value.volumes[]?; .target == "/etc/riftal/pit"
        and (.source | endswith("designer/pit")) and .read_only) | not))
    | .key' <<<"$1"
}
check "instance and instance-b both run the pit delivery after the world index delivery, designer/pit mounted read-only" \
  '[ -z "$(unpitted "$real")" ]'
check "an instance without the pit mount is caught" \
  '[ "$(unpitted "$(edited "0,/designer\/pit:/{/designer\/pit:/d}")")" = instance ]'
check "an instance-b without the pit mount is caught" \
  '[ "$(unpitted "$(edited "/designer\/pit:/{x;s/\$/x/;/^xx\$/{x;d};x}")")" = instance-b ]'
check "a pit mount that lost :ro is caught" \
  '[ "$(unpitted "$(edited "0,/etc\/riftal\/pit:ro/s#/etc/riftal/pit:ro#/etc/riftal/pit#")")" = instance ]'
check "an instance without the pit delivery in its command is caught" \
  '[ "$(unpitted "$(edited "/- \/plugins\/deliver-pit-index.sh/{N;d}")")" = instance ]'
check "an instance-b without the pit delivery in its command is caught" \
  '[ "$(unpitted "$(edited "s#\"bash\", \"/plugins/deliver-pit-index.sh\", ##")")" = instance-b ]'

# Runs a copy of the delivery script $1 with /etc/riftal and /data moved under
# a scratch root; the rest is the command it hands over to. A stale index
# already sits in RiftalGangs' folder.
PIT_DIR="$DIR/../../../designer/pit"
pit_deliver() {
  local script="$1" root="$work/pit-deliver"
  shift
  rm -rf "$root"
  mkdir -p "$root/etc" "$root/data/plugin_data/RiftalGangs"
  cp -R "$PIT_DIR" "$root/etc/pit"
  printf '{}' > "$root/data/plugin_data/RiftalGangs/pit_index.json"
  sed -e "s#/etc/riftal#$root/etc#g; s#/data#$root/data#g" "$script" > "$root/deliver.sh"
  bash "$root/deliver.sh" "$@" > "$root/out" 2>&1
}
# The plugins that read PitGeometry and whose data folder lacks, or holds a
# different copy of, a file the pit manifest names.
unfilled() {
  local plugin file
  for plugin in RiftalMines RiftalRanks RiftalCells RiftalGangs RiftalRiots RiftalEffects RiftalRares RiftalWelcome RiftalFeedback; do
    while read -r _ file; do
      cmp -s "$PIT_DIR/$file" "$work/pit-deliver/data/plugin_data/$plugin/$file" || { echo "$plugin"; break; }
    done < "$PIT_DIR/pit.sha256"
  done
}
check "every plugin the delivery serves gets the pit index and all 18 sets byte for byte, and the start command runs" \
  '[ "$(wc -l < "$PIT_DIR/pit.sha256")" -eq 19 ] && pit_deliver "$DIR/../deliver-pit-index.sh" printf "%s|" a "b c" &&
    [ -z "$(unfilled)" ] && [ "$(cat "$work/pit-deliver/out")" = "a|b c|" ]'
for skipped in RiftalGangs RiftalRiots RiftalEffects RiftalRares RiftalWelcome RiftalFeedback; do
  check "a pit delivery that skips $skipped is caught" \
    'sed "/^for plugin in /s/ $skipped//" "$DIR/../deliver-pit-index.sh" > "$work/skips.sh" &&
      ! cmp -s "$DIR/../deliver-pit-index.sh" "$work/skips.sh" && pit_deliver "$work/skips.sh" true &&
      [ "$(unfilled)" = "$skipped" ]'
done

printf '\n== the built levels reach instance and no other service (ADR 009 item 6)\n'
# Services with a zone list that do not run seed-levels.sh straight after the
# delivery, or that lack, for some listed zone, one read-only mount of
# riftal_smoke_level_<zone> at /etc/riftal/levels/<zone> backed by an external
# volume. External, because a volume compose created would be empty.
unseeded() {
  jq -r '. as $m | .services | to_entries[] | .value as $v
    | select(($v.environment.RIFTAL_LEVEL_ZONES // "") != "")
    | select(($v.command[6:8] != ["bash", "/plugins/seed-levels.sh"])
      or ([$v.environment.RIFTAL_LEVEL_ZONES | split(" ")[] | select(. != "")]
        | any(.[]; . as $z
          | ([$v.volumes[]? | select(.target == "/etc/riftal/levels/\($z)"
              and .source == "riftal_smoke_level_\($z)" and .read_only == true)] | length != 1)
            or ($m.volumes["riftal_smoke_level_\($z)"].external != true))))
    | .key' <<<"$1"
}
levelled() {
  jq -r '.services | to_entries[]
    | select(any(.value.volumes[]?; .target | startswith("/etc/riftal/levels/"))
      or (.value.environment.RIFTAL_LEVEL_ZONES // "") != "")
    | "\(.key)=\(.value.environment.RIFTAL_LEVEL_ZONES // "")"' <<<"$1"
}
check "only instance lists a zone or mounts a level, lumber, mine_a, mine_b, mine_c, quarry, farm, pit and plots, and it runs the seed step beside the delivery" \
  '[ -z "$(unseeded "$real")" ] && [ "$(levelled "$real")" = "instance=lumber mine_a mine_b mine_c quarry farm pit plots" ]'
check "an instance without the seed step is caught" \
  '[ "$(unseeded "$(edited "/- \/plugins\/seed-levels.sh/{N;d}")")" = instance ]'
check "a level mount that lost :ro is caught" \
  '[ "$(unseeded "$(edited "s#/etc/riftal/levels/lumber:ro#/etc/riftal/levels/lumber#")")" = instance ]'
check "a level volume compose would create itself is caught" \
  '[ "$(unseeded "$(edited "/^    external: true/d")")" = instance ]'
check "a listed zone with no level mount is caught" \
  '[ "$(unseeded "$(edited "/riftal_smoke_level_mine_a:\/etc/d")")" = instance ]'
check "a listed zone whose volume compose would create itself is caught" \
  '[ "$(unseeded "$(edited "/^  riftal_smoke_level_mine_a:/,/external/{/external/d}")")" = instance ]'
check "a last listed zone with no level mount is caught" \
  '[ "$(unseeded "$(edited "/riftal_smoke_level_plots:[/]etc/d")")" = instance ]'
check "a last listed zone whose volume compose would create itself is caught" \
  '[ "$(unseeded "$(edited "/^  riftal_smoke_level_plots:/,/external/{/external/d}")")" = instance ]'
check "a zone list on instance-b is caught" \
  '[ "$(levelled "$(edited "/INSTANCE_ID: \${INSTANCE_B_ID}/a\      RIFTAL_LEVEL_ZONES: lumber")")" = "instance=lumber mine_a mine_b mine_c quarry farm pit plots
instance-b=lumber" ]'

printf '\n== instance boots the pit at view distance 16 (riftal-infra#1508)\n'
# Tokens of instance's POCKETMINE_ARGS that start with $2, in $1's model.
instance_flag() {
  jq -r '.services.instance.environment.POCKETMINE_ARGS // "" | split(" ")[] | select(startswith($f))' --arg f "$2" <<<"$1"
}
check "instance's one --level-name is the pit, with view-distance 16 and max-players 1869, the pit's cell count" \
  '[ "$(instance_flag "$real" --level-name)" = --level-name=pit ] &&
    [ "$(instance_flag "$real" --view-distance)" = --view-distance=16 ] &&
    [ "$(instance_flag "$real" --max-players)" = --max-players=1869 ]'
check "a default level other than the pit is caught" \
  '[ "$(instance_flag "$(edited "s/--level-name=pit/--level-name=mine_a/")" --level-name)" != --level-name=pit ]'
check "a max-players above the pit's 1869 cells is caught" \
  '[ "$(instance_flag "$(edited "s/--max-players=1869/--max-players=1870/")" --max-players)" != --max-players=1869 ]'

printf '\n== link-replaced.sh gives pharynx the folder a virion requires (riftal-infra#579)\n'
# Lays out vendor/ as composer install leaves it for mines: libasynql, a
# virion, requires pocketmine/pocketmine-mp. Pinned, the fork replaces that
# name. Unpinned, the name is installed itself, and a package replacing a name
# no virion requires sits beside it.
fixture() {
  local root="$work/link/$1" core
  rm -rf "$root"
  mkdir -p "$root/vendor/composer" "$root/vendor/poggit/libasynql"
  local virion='{"name": "poggit/libasynql", "require": {"pocketmine/pocketmine-mp": "^5.0.0"}, "extra": {"virion": {"spec": "3.0"}}}'
  if [ "$1" = pinned ]; then
    core='{"name": "axolotl-pm/pocketmine-mp", "replace": {"pocketmine/pocketmine-mp": "5.49.1"}}'
    mkdir -p "$root/vendor/axolotl-pm/pocketmine-mp"
  else
    core='{"name": "pocketmine/pocketmine-mp"}, {"name": "x/polyfill", "replace": {"symfony/polyfill-ctype": "*"}}'
    mkdir -p "$root/vendor/pocketmine/pocketmine-mp" "$root/vendor/x/polyfill"
  fi
  printf '{"packages": [%s, %s]}\n' "$virion" "$core" > "$root/vendor/composer/installed.json"
}
# Runs link-replaced.sh in the fixture $1 as the README's build does, from the
# plugin folder, in a PHP image so the host needs no PHP. Prints its output.
link() {
  docker run --rm --network none -m 1g --cpus 1 --user "$(id -u):$(id -g)" \
    -v "$work/link/$1:/p" -v "$DIR/link-replaced.sh:/link-replaced.sh:ro" -w /p \
    php:8.3-cli-alpine sh /link-replaced.sh
}
pinned="$work/link/pinned/vendor"
fixture pinned
fixture unpinned
check "pinned to the fork, vendor/pocketmine/pocketmine-mp is linked to vendor/axolotl-pm/pocketmine-mp" \
  'out="$(link pinned)" && [ -L "$pinned/pocketmine/pocketmine-mp" ] &&
    [ "$(cd "$pinned/pocketmine/pocketmine-mp" && pwd -P)" = "$(cd "$pinned/axolotl-pm/pocketmine-mp" && pwd -P)" ] &&
    [ "$out" = "linked vendor/pocketmine/pocketmine-mp to vendor/axolotl-pm/pocketmine-mp, which replaces it" ]'
check "a second run links nothing and leaves the link as it was" \
  'out="$(link pinned)" && [ -z "$out" ] &&
    [ "$(readlink "$pinned/pocketmine/pocketmine-mp")" = ../axolotl-pm/pocketmine-mp ]'
check "unpinned, nothing is linked, not even a replaced name no virion requires" \
  'out="$(link unpinned)" && [ -z "$out" ] && [ ! -e "$work/link/unpinned/vendor/symfony" ] &&
    [ -z "$(find "$work/link/unpinned" -type l)" ]'

printf '\n== the template keeps the plugin'"'"'s shipped tuning (riftal-infra#262)\n'
# The plugin throws on enable without a scalar key and reads a missing
# join_teleport as off, so the template has to carry them. The comparison reads
# riftal-game's shipped configs from images/riftal-game-snapshot, a copy of the
# commit SOURCE names, so it runs the same on every checkout and never reads a
# riftal-game tree another job is moving. Any change to one of those configs
# lands with refresh-riftal-game-snapshot.sh and the template change it needs.
SNAPSHOT="$DIR/../../riftal-game-snapshot"
SHIPPED="$SNAPSHOT/mines/resources/config.yml"
RANKS_SHIPPED="$SNAPSHOT/ranks/resources/config.yml"
ACCOUNTS_SHIPPED="$SNAPSHOT/accounts/resources/config.yml"
ECONOMY_SHIPPED="$SNAPSHOT/economy/resources/config.yml"
PLOTS_SHIPPED="$SNAPSHOT/plots/resources/config.yml"
GANGS_SHIPPED="$SNAPSHOT/gangs/resources/config.yml"
CELLS_SHIPPED="$SNAPSHOT/cells/resources/config.yml"
CUSTODY_SHIPPED="$SNAPSHOT/custody/resources/config.yml"
check "the snapshot names the riftal-game commit it was taken from" \
  '[ "$(wc -l < "$SNAPSHOT/SOURCE")" -eq 1 ] && grep -qE "^[0-9a-f]{40}$" "$SNAPSHOT/SOURCE"'
# Compares the snapshot with the eight configs under $1, a riftal-game checkout.
# It runs only when RIFTAL_GAME_DIR names one, so a CI run with no checkout
# takes the snapshot alone. LIVE counts these checks apart from the expected
# total, which holds with or without a checkout.
LIVE=0
live_drift() {
  local plugin
  local checkout="$1"
  for plugin in mines ranks accounts economy plots gangs cells custody; do
    LIVE=$((LIVE + 1))
    check "the snapshot's $plugin config is the one in riftal-game at $checkout" \
      'cmp -s "$SNAPSHOT/$plugin/resources/config.yml" "$checkout/$plugin/resources/config.yml"'
  done
}
if [ -n "${RIFTAL_GAME_DIR:-}" ]; then live_drift "$RIFTAL_GAME_DIR"; fi
game="$work/game"
for plugin in mines ranks accounts economy plots gangs cells custody; do
  mkdir -p "$game/$plugin/resources"
  cp "$SNAPSHOT/$plugin/resources/config.yml" "$game/$plugin/resources/config.yml"
done
check "a checkout equal to the snapshot passes the live comparison" \
  '[ "$(LIVE=0; FAILURES=0; live_drift "$game" >/dev/null; echo "$FAILURES $LIVE")" = "0 8" ]'
sed 's/^refill_blocks_per_tick:.*/refill_blocks_per_tick: 1/' "$SHIPPED" > "$game/mines/resources/config.yml"
check "a checkout whose mines config differs from the snapshot fails the live comparison" \
  '! cmp -s "$SHIPPED" "$game/mines/resources/config.yml" &&
    [ "$(LIVE=0; FAILURES=0; live_drift "$game" >/dev/null; echo "$FAILURES")" = 1 ]'
# Every top-level key, whether it holds a scalar or opens a section.
keys() { grep -oE '^[^[:space:]#-][^:]*:' "$1" | sort -u; }
# Top-level keys holding a scalar. The database and worlds sections hold
# none, so the values the template overrides on purpose stay out of it.
tuning() { grep -E '^[^[:space:]#-][^:]*:[[:space:]]*[^[:space:]#]' "$1" | sed 's/[[:space:]]*$//' | sort; }
# Every section's header and entries, comments and blank lines dropped,
# except database and worlds, which the template overrides on purpose.
sections() {
  awk '/^[^[:space:]#]/ { keep = /^[^:]*:[[:space:]]*$/ && !/^(database|worlds):/ }
    keep && /[^[:space:]]/ && !/^[[:space:]]*#/' "$1" | sed 's/[[:space:]]*$//'
}
# Top-level keys in the shipped file $1 that the template lacks.
missing() { comm -23 <(keys "$1") <(keys "$TEMPLATE"); }
mutated="$work/shipped.yml"
check "every scalar key in riftal-game's mines config.yml matches the template" \
  '[ -n "$(tuning "$SHIPPED")" ] && [ "$(tuning "$SHIPPED")" = "$(tuning "$TEMPLATE")" ]'
check "every top-level key in riftal-game's mines config.yml, section or scalar, is in the template" \
  '[ -n "$(keys "$SHIPPED")" ] && [ -z "$(missing "$SHIPPED")" ]'
check "every section in riftal-game's mines config.yml but database and worlds matches the template" \
  '[ -n "$(sections "$SHIPPED")" ] && [ "$(sections "$SHIPPED")" = "$(sections "$TEMPLATE")" ]'
check "a shipped doorway destination the template does not carry is caught" \
  'sed "s/^      to: \"farm_spawn\"/      to: \"elsewhere\"/" "$SHIPPED" > "$mutated" &&
    ! cmp -s "$SHIPPED" "$mutated" && [ "$(sections "$mutated")" != "$(sections "$TEMPLATE")" ]'
check "a shipped doorway check_ticks the template does not carry is caught" \
  'sed "s/^  check_ticks: .*/  check_ticks: 3/" "$SHIPPED" > "$mutated" &&
    ! cmp -s "$SHIPPED" "$mutated" && [ "$(sections "$mutated")" != "$(sections "$TEMPLATE")" ]'
PIT_INDEX="$DIR/../../../designer/pit/pit_index.json"
# The region names, and the destination names, in config $1's doorways.
doorway_regions() { sed -n '/^doorways:/,/^[^[:space:]]/s/^    \([a-z_]*\):$/\1/p' "$1" | sort -u; }
doorway_targets() { sed -n '/^doorways:/,/^[^[:space:]]/s/^      to: "\(.*\)"$/\1/p' "$1" | sort -u; }
# Regions of config $1 the delivered pit index does not bound, then destinations
# neither delivered index holds. The plugin enables either way and leaves that
# doorway off or shut.
dead_doorways() {
  comm -23 <(doorway_regions "$1") <(jq -r '.doorways | keys[]' "$PIT_INDEX" | tr -d '\r' | sort -u)
  comm -23 <(doorway_targets "$1") <({ jq -r '.locations[].name' "$DIR/../../../designer/world_index.json"
    jq -r '(.warps // {}), (.points // {}) | keys[]' "$PIT_INDEX"; } | tr -d '\r' | sort -u)
}
check "the delivered indexes hold every doorway region and destination the template names" \
  '[ "$(doorway_regions "$TEMPLATE" | wc -l)" -eq 8 ] && [ "$(doorway_targets "$TEMPLATE" | wc -l)" -eq 8 ] &&
    [ -z "$(dead_doorways "$TEMPLATE")" ]'
check "a doorway region or destination neither index holds is caught" \
  'sed "s/^    portal_farm:/    portal_gone:/; s/\"quarry_spawn\"/\"nowhere\"/" "$TEMPLATE" > "$mutated" &&
    [ "$(dead_doorways "$mutated")" = "$(printf "%s\n" portal_gone nowhere)" ]'
# The layers config $1's pit rings name, and those of them the delivered pit
# index gives no mine set, on which the plugin disables itself.
pit_rings() { sed -n '/^pit:/,/^[^[:space:]]/s/^    - layer: \([0-9]*\)$/\1/p' "$1"; }
setless_rings() {
  comm -23 <(pit_rings "$1" | sort) <(jq -r '.layers[] | select(.mine.set) | .layer' "$PIT_INDEX" | tr -d '\r' | sort)
}
check "the template's pit rings are layers 1 to 14, each with a mine set in the delivered pit index" \
  '[ "$(pit_rings "$TEMPLATE" | tr "\n" " ")" = "1 2 3 4 5 6 7 8 9 10 11 12 13 14 " ] && [ -z "$(setless_rings "$TEMPLATE")" ]'
check "a pit ring the delivered index holds no mine set for is caught" \
  'sed "s/^    - layer: 3$/    - layer: 99/" "$TEMPLATE" > "$mutated" && [ "$(setless_rings "$mutated")" = 99 ]'
# Zones in the space-separated list $2 that the worlds section of config $1
# does not register under its own name and fragment file. RiftalCustody
# refuses every break but a crafting table in a zone no registered fragment
# declares an interior for. The pit and plots are the seeded zones with no
# fragment: the pit's mines are the position sets pit_index.json delivers, and
# plots has no mines, so custody gives it its own rule, not a worlds entry.
unregistered() {
  comm -23 <(tr ' ' '\n' <<<"$2" | grep -v -e '^pit$' -e '^plots$' | grep . | sort -u) \
    <(sed -n '/^worlds:/,/^[^[:space:]]/s/^  \([a-z0-9_]*\): "worlds\/\1\.json"$/\1/p' "$1" | sort -u)
}
compose_zones="$(jq -r '.services.instance.environment.RIFTAL_LEVEL_ZONES // ""' <<<"$real")"
INSTANCES="$DIR/../../../instances"
check "every zone instance in compose.yaml seeds is registered in the template's worlds" \
  '[ -n "$compose_zones" ] && [ -z "$(unregistered "$TEMPLATE" "$compose_zones")" ]'
check "every zone an instances/ definition seeds is registered in the template's worlds" \
  'defs="$(ls "$INSTANCES"/*/instance.env)" && [ -n "$defs" ] && ( for env in $defs; do
    zones="$(sed -n "s/^RIFTAL_LEVEL_ZONES=//p" "$env")"
    [ -n "$zones" ] && [ -z "$(unregistered "$TEMPLATE" "$zones")" ] || exit 1
  done )'
check "a template that drops mine_a from worlds is caught" \
  'sed "/^  mine_a:/d" "$TEMPLATE" > "$mutated" && ! cmp -s "$TEMPLATE" "$mutated" &&
    [ "$(unregistered "$mutated" "$compose_zones")" = mine_a ]'
check "a worlds entry naming another zone's fragment does not register the zone" \
  'sed "s#\"worlds/mine_a.json\"#\"worlds/mine_b.json\"#" "$TEMPLATE" > "$mutated" &&
    [ "$(unregistered "$mutated" "$compose_zones")" = mine_a ]'
check "a shipped value the template does not carry is caught" \
  'sed "s/^refill_blocks_per_tick:.*/refill_blocks_per_tick: 1/" "$SHIPPED" > "$mutated" &&
    [ "$(tuning "$mutated")" != "$(tuning "$TEMPLATE")" ]'
check "a shipped scalar whose key holds a digit or hyphen is caught" \
  '{ cat "$SHIPPED"; printf "refill_v2-budget: 3\n"; } > "$mutated" &&
    [ "$(tuning "$mutated")" != "$(tuning "$TEMPLATE")" ]'
check "a shipped section the template lacks is caught" \
  '{ cat "$SHIPPED"; printf "messages:\n  reset: x\n"; } > "$mutated" &&
    [ "$(missing "$mutated")" = "messages:" ]'
# Every line but comments, blanks and the schema, the one line a dev config
# overrides on purpose.
settings() { grep -vE '^[[:space:]]*(#|$|schema:)' "$1" | sed 's/[[:space:]]*$//'; }
check "every line in riftal-game's ranks config.yml but the schema matches the ranks config" \
  '[ -n "$(settings "$RANKS_SHIPPED")" ] && [ "$(settings "$RANKS_SHIPPED")" = "$(settings "$RANKS_CONFIG")" ]'
check "a shipped rank-up cost the ranks config does not carry is caught" \
  'sed "s/^  \"C\": {cost_minor_units: [0-9]*/  \"C\": {cost_minor_units: 200/" "$RANKS_SHIPPED" > "$mutated" &&
    ! cmp -s "$RANKS_SHIPPED" "$mutated" && [ "$(settings "$mutated")" != "$(settings "$RANKS_CONFIG")" ]'
check "a shipped rankup_claim value the ranks config does not carry is caught" \
  'sed "s/^  lease_seconds: .*/  lease_seconds: 999/" "$RANKS_SHIPPED" > "$mutated" &&
    ! cmp -s "$RANKS_SHIPPED" "$mutated" && [ "$(settings "$mutated")" != "$(settings "$RANKS_CONFIG")" ]'
# The lines inside the top-level database section, comments dropped, schema
# excepted: the one line the ranks config overrides on purpose.
dbsection() {
  sed -n '/^database:/,/^[^[:space:]]/{/^[[:space:]]/p}' "$1" |
    grep -vE '^[[:space:]]*(#|schema:)' | sed 's/[[:space:]]*$//'
}
check "every database line in riftal-game's ranks config.yml but the schema matches the ranks config" \
  '[ -n "$(dbsection "$RANKS_SHIPPED")" ] && [ "$(dbsection "$RANKS_SHIPPED")" = "$(dbsection "$RANKS_CONFIG")" ]'
check "a shipped database.port the ranks config does not carry is caught" \
  'sed "s/^  port:.*/  port: 3307/" "$RANKS_SHIPPED" > "$mutated" &&
    [ "$(dbsection "$mutated")" != "$(dbsection "$RANKS_CONFIG")" ]'
check "every line in riftal-game's accounts config.yml but the schema matches the accounts config" \
  '[ -n "$(settings "$ACCOUNTS_SHIPPED")" ] && [ "$(settings "$ACCOUNTS_SHIPPED")" = "$(settings "$ACCOUNTS_CONFIG")" ]'
check "a shipped database.port the accounts config does not carry is caught" \
  'sed "s/^  port:.*/  port: 3307/" "$ACCOUNTS_SHIPPED" > "$mutated" &&
    [ "$(settings "$mutated")" != "$(settings "$ACCOUNTS_CONFIG")" ]'
# The price page's screen flag in config $1, empty when it has no price-page section.
price_screen() { sed -n '/^price-page:/,/^[^[:space:]#]/s/^  screen: \(.*\)$/\1/p' "$1"; }
# Config $1 with the price page's screen switched on, the one line the economy
# config sets where the plugin ships it off.
price_screen_on() { sed '/^price-page:/,/^[^[:space:]#]/s/^  screen: false$/  screen: true/' "$1"; }
check "every line in riftal-game's economy config.yml but the schema and the price page's screen matches the economy config" \
  '[ -n "$(settings "$ECONOMY_SHIPPED")" ] && [ -n "$(price_screen "$ECONOMY_SHIPPED")" ] &&
    [ "$(price_screen_on "$ECONOMY_SHIPPED" | settings /dev/stdin)" = "$(settings "$ECONOMY_CONFIG")" ]'
check "the economy config switches the price page on" \
  '[ "$(price_screen "$ECONOMY_CONFIG")" = true ]'
check "an economy config with the price page off is caught" \
  'sed "/^price-page:/,/^[^[:space:]#]/s/^  screen: true\$/  screen: false/" "$ECONOMY_CONFIG" > "$mutated" &&
    [ "$(price_screen "$mutated")" = false ]'
check "a shipped price page value the economy config does not carry is caught" \
  'sed "s/^  most: .*/  most: 1/" "$ECONOMY_SHIPPED" > "$mutated" &&
    ! cmp -s "$ECONOMY_SHIPPED" "$mutated" &&
    [ "$(price_screen_on "$mutated" | settings /dev/stdin)" != "$(settings "$ECONOMY_CONFIG")" ]'
check "a shipped sell shop price the economy config does not carry is caught" \
  'sed "s/^    \"minecraft:coal\": .*/    \"minecraft:coal\": 6/" "$ECONOMY_SHIPPED" > "$mutated" &&
    [ "$(settings "$mutated")" != "$(settings "$ECONOMY_CONFIG")" ]'
check "every line in riftal-game's plots config.yml but the schema matches the plots config" \
  '[ -n "$(settings "$PLOTS_SHIPPED")" ] && [ "$(settings "$PLOTS_SHIPPED")" = "$(settings "$PLOTS_CONFIG")" ]'
check "a shipped plots-world the plots config does not carry is caught" \
  'sed "s/^plots-world:.*/plots-world: \"elsewhere\"/" "$PLOTS_SHIPPED" > "$mutated" &&
    [ "$(settings "$mutated")" != "$(settings "$PLOTS_CONFIG")" ]'
check "the plots config keeps the land map off" \
  'grep -qx "map-screen: false" "$PLOTS_CONFIG"'
check "a plots config with the land map on is caught" \
  'sed "s/^map-screen: false\$/map-screen: true/" "$PLOTS_CONFIG" > "$mutated" &&
    ! grep -qx "map-screen: false" "$mutated" && [ "$(settings "$PLOTS_SHIPPED")" != "$(settings "$mutated")" ]'
check "a shipped shop chest wait the economy config does not carry is caught" \
  'sed "s/^  wait-seconds: .*/  wait-seconds: 1/" "$ECONOMY_SHIPPED" > "$mutated" &&
    ! cmp -s "$ECONOMY_SHIPPED" "$mutated" &&
    [ "$(price_screen_on "$mutated" | settings /dev/stdin)" != "$(settings "$ECONOMY_CONFIG")" ]'
check "every line in riftal-game's gangs config.yml but the schema matches the gangs config" \
  '[ -n "$(settings "$GANGS_SHIPPED")" ] && [ "$(settings "$GANGS_SHIPPED")" = "$(settings "$GANGS_CONFIG")" ]'
check "a shipped gang level threshold the gangs config does not carry is caught" \
  'sed "s/^  - {threshold: 20000,/  - {threshold: 20001,/" "$GANGS_SHIPPED" > "$mutated" &&
    ! cmp -s "$GANGS_SHIPPED" "$mutated" && [ "$(settings "$mutated")" != "$(settings "$GANGS_CONFIG")" ]'

check "every line in riftal-game's cells config.yml but the schema matches the cells config" \
  '[ -n "$(settings "$CELLS_SHIPPED")" ] && [ "$(settings "$CELLS_SHIPPED")" = "$(settings "$CELLS_CONFIG")" ]'
check "the welcome config switches the menu on" \
  'grep -qx "menu-screen: true" "$WELCOME_CONFIG"'
check "a welcome config with the menu off is caught" \
  'sed "s/^menu-screen: true\$/menu-screen: false/" "$WELCOME_CONFIG" > "$mutated" &&
    ! grep -qx "menu-screen: true" "$mutated"'
check "the gangs config keeps the gang page off" \
  'grep -qx "gang-screen: false" "$GANGS_CONFIG"'
check "a gangs config with the gang page on is caught" \
  'sed "s/^gang-screen: false\$/gang-screen: true/" "$GANGS_CONFIG" > "$mutated" &&
    ! grep -qx "gang-screen: false" "$mutated" && [ "$(settings "$GANGS_SHIPPED")" != "$(settings "$mutated")" ]'
check "a shipped rank layer the cells config does not carry is caught" \
  'sed "s/^  \"C\": 3/  \"C\": 4/" "$CELLS_SHIPPED" > "$mutated" &&
    ! cmp -s "$CELLS_SHIPPED" "$mutated" && [ "$(settings "$mutated")" != "$(settings "$CELLS_CONFIG")" ]'

printf '\n== the rank ladder reaches M and N, and both get a layer 12 cell (riftal-infra#1525)\n'
# CellPicker caps a rank's layer at the deepest layer holding cells
# (riftal-game's cells/src/RiftalGames/Cells/CellPicker.php, rankLayer()), and
# the delivered pit index holds cells on layers 1 to 12 only, so ranks M and N
# map to layers 13 and 14 and are placed on layer 12.
ladder() { sed -n 's/^rank_order: \[\(.*\)\]$/\1/p' "$1" | tr -d ' "\r' | tr ',' '\n'; }
layer_ranks() { sed -n '/^rank-layers:/,/^[^[:space:]]/s/^  "\([A-Z]*\)": [0-9]*$/\1/p' "$1"; }
rank_layer() { sed -n "/^rank-layers:/,/^[^[:space:]]/s/^  \"$2\": \([0-9]*\)\$/\1/p" "$1"; }
deepest_cell_layer() { jq '[.cells[].layer] | max' "$1" | tr -d '\r'; }
# The layer config $1 places rank $3 on over the pit index $2, empty when the
# config does not name the rank.
placed_layer() {
  local layer deepest
  layer="$(rank_layer "$1" "$3")"
  deepest="$(deepest_cell_layer "$2")"
  [ -n "$layer" ] && [ -n "$deepest" ] && printf '%s\n' $((layer < deepest ? layer : deepest))
  return 0
}
# Of M and N, those that rank_order in $1 does not hold.
absent_from_ladder() {
  local rank
  for rank in M N; do ladder "$1" | grep -x "$rank" >/dev/null || printf '%s\n' "$rank"; done
}
# Of M and N, those that rank-layers in $1 does not map.
absent_from_layers() {
  local rank
  for rank in M N; do layer_ranks "$1" | grep -x "$rank" >/dev/null || printf '%s\n' "$rank"; done
}
for config in "$RANKS_CONFIG" "$GANGS_CONFIG"; do
  for rank in M N; do
    check "$(basename "$config")'s rank_order holds rank $rank" \
      '! grep -qx "$rank" <<<"$(absent_from_ladder "$config")"'
  done
done
for rank in M N; do
  check "RiftalCells.config.yml's rank-layers maps rank $rank" \
    '! grep -qx "$rank" <<<"$(absent_from_layers "$CELLS_CONFIG")"'
done
check "the ranks ladder is A to N and the gangs ladder is the same" \
  '[ "$(ladder "$RANKS_CONFIG" | tr -d "\n")" = ABCDEFGHIJKLMN ] && [ "$(ladder "$GANGS_CONFIG")" = "$(ladder "$RANKS_CONFIG")" ]'
# The ranks of config $1's pit rings. A rank with no ring has no block that
# counts toward the next rank.
ring_ranks() { sed -n '/^pit:/,/^[^[:space:]]/s/^      rank: "\([A-Z]*\)"$/\1/p' "$1"; }
check "the template's pit rings take the ladder's ranks in order, one layer mine each" \
  '[ "$(ring_ranks "$TEMPLATE")" = "$(ladder "$RANKS_CONFIG")" ]'
check "a template without layer 4's ring leaves rank D with no mine" \
  'sed "/^    - layer: 4\$/,/^      reset_percent:/d" "$TEMPLATE" > "$mutated" &&
    [ "$(comm -23 <(ladder "$RANKS_CONFIG") <(ring_ranks "$mutated"))" = D ]'
check "the cells rank-layers names the ladder's ranks in order, one layer each from 1 to 14" \
  '[ "$(layer_ranks "$CELLS_CONFIG")" = "$(ladder "$RANKS_CONFIG")" ] &&
    [ "$(for r in $(ladder "$RANKS_CONFIG"); do rank_layer "$CELLS_CONFIG" "$r"; done | tr "\n" " ")" = "1 2 3 4 5 6 7 8 9 10 11 12 13 14 " ]'
check "the delivered pit index holds cells on layers 1 to 12 and none deeper" \
  '[ "$(jq -r "[.cells[].layer] | unique | map(tostring) | join(\",\")" "$PIT_INDEX" | tr -d "\r")" = 1,2,3,4,5,6,7,8,9,10,11,12 ]'
for rank in M N; do
  check "a rank $rank bot is placed on a layer 12 cell" \
    '[ "$(placed_layer "$CELLS_CONFIG" "$PIT_INDEX" "$rank")" = 12 ]'
done
check "a ranks ladder that ends at L names M and N as absent" \
  'sed "s/, \"M\", \"N\"\]/]/" "$RANKS_CONFIG" > "$mutated" && ! cmp -s "$RANKS_CONFIG" "$mutated" &&
    [ "$(absent_from_ladder "$mutated" | tr "\n" " ")" = "M N " ]'
check "a cells rank-layers without rank N names N as absent" \
  'sed "/^  \"N\": 14\$/d" "$CELLS_CONFIG" > "$mutated" && ! cmp -s "$CELLS_CONFIG" "$mutated" &&
    [ "$(absent_from_layers "$mutated")" = N ]'
check "a cells rank-layers that maps N to layer 11 places it off layer 12" \
  'sed "s/^  \"N\": 14\$/  \"N\": 11/" "$CELLS_CONFIG" > "$mutated" &&
    [ "$(placed_layer "$mutated" "$PIT_INDEX" N)" = 11 ]'
check "a pit index with no layer 12 cells places rank N on layer 11" \
  'jq "del(.cells[] | select(.layer == 12))" "$PIT_INDEX" > "$mutated" &&
    [ "$(placed_layer "$CELLS_CONFIG" "$mutated" N)" = 11 ]'

printf '\n== a full layer 12 overflows rank N to layer 11, then 10, and a full pit kicks (riftal-infra#1525)\n'
# CellPicker::pick walks the rank layer and every layer above it, then the
# layers below, taking the first free cell by id in each. This models that walk
# for joins that hold no remembered cell and are never released: the layer of
# the cell join number $3 takes, or "none" when that join is kicked, for joins
# at rank layer $2 over the pit index $1.
join_layer() {
  jq -r --argjson layer "$2" --argjson joins "$3" '
    (.cells | sort_by(.id)) as $cells
    | ($cells | map({(.id): .layer}) | add) as $layer_of
    | ($cells | group_by(.layer) | map({key: (.[0].layer | tostring), value: map(.id)}) | from_entries) as $by
    | ([$cells[].layer] | max) as $deepest
    | ([range($layer; 0; -1)] + [range($layer + 1; $deepest + 1)]) as $walk
    | reduce range($joins) as $i ({held: {}, last: null};
        . as $s
        | (first($walk[] | first(($by[tostring] // [])[] | select($s.held[.] | not))) // null) as $id
        | if $id == null then .last = null else .held[$id] = true | .last = $layer_of[$id] end)
    | .last // "none"' "$1" | tr -d '\r'
}
layer_cells() { jq "[.cells[] | select(.layer == $2)] | length" "$1" | tr -d '\r'; }
n_layer="$(placed_layer "$CELLS_CONFIG" "$PIT_INDEX" N)"
cells_12="$(layer_cells "$PIT_INDEX" 12)"
cells_11="$(layer_cells "$PIT_INDEX" 11)"
cells_1="$(layer_cells "$PIT_INDEX" 1)"
cells_all="$(jq '.cells | length' "$PIT_INDEX" | tr -d '\r')"
check "the last cell on layer 12 goes to a rank N join" \
  '[ "$(join_layer "$PIT_INDEX" "$n_layer" "$cells_12")" = 12 ]'
check "with layer 12 full, the next rank N join takes layer 11" \
  '[ "$(join_layer "$PIT_INDEX" "$n_layer" $((cells_12 + 1)))" = 11 ]'
check "with layer 11 also full, the next rank N join takes layer 10" \
  '[ "$(join_layer "$PIT_INDEX" "$n_layer" $((cells_12 + cells_11)))" = 11 ] &&
    [ "$(join_layer "$PIT_INDEX" "$n_layer" $((cells_12 + cells_11 + 1)))" = 10 ]'
check "the last free cell in the pit goes to a rank N join, on layer 1" \
  '[ "$(join_layer "$PIT_INDEX" "$n_layer" "$cells_all")" = 1 ]'
check "with layers 1 to 12 all full, the next rank N join gets no cell and is kicked" \
  '[ "$(join_layer "$PIT_INDEX" "$n_layer" $((cells_all + 1)))" = none ]'
check "with layer 1 full, the next rank A join overflows to layer 2" \
  '[ "$(join_layer "$PIT_INDEX" 1 "$cells_1")" = 1 ] &&
    [ "$(join_layer "$PIT_INDEX" 1 $((cells_1 + 1)))" = 2 ]'
check "a pit index with no layer 11 cells sends the overflow past it to layer 10" \
  'jq "del(.cells[] | select(.layer == 11))" "$PIT_INDEX" > "$mutated" &&
    [ "$(join_layer "$mutated" "$n_layer" $((cells_12 + 1)))" = 10 ]'
check "a pit index with one more cell gives the join after a full pit a cell" \
  'jq ".cells += [.cells[0] | .id = \"L01-R9-999\"]" "$PIT_INDEX" > "$mutated" &&
    [ "$(join_layer "$mutated" "$n_layer" $((cells_all + 1)))" = 1 ]'

printf '\n== cells and custody name the level instance boots (riftal-infra#1508)\n'
# Nothing here configures custody, which runs on the config it ships. cells and
# custody only agree with the compose file while the world cells places a player
# in and the one custody keeps static are the instance's default level.
default_level() { instance_flag "$real" --level-name | sed 's/^--level-name=//'; }
cells_world() { sed -n 's/^pit-world: "\(.*\)"$/\1/p' "$1"; }
static_worlds() { sed -n 's/^static-worlds: \[\(.*\)\]$/\1/p' "$1" | tr -d ' ' | tr ',' '\n'; }
check "the cells config's pit-world is the level instance boots as its default" \
  '[ -n "$(default_level)" ] && [ "$(cells_world "$CELLS_CONFIG")" = "$(default_level)" ]'
check "custody's shipped static-worlds holds the level instance boots as its default" \
  '[ -n "$(default_level)" ] && static_worlds "$CUSTODY_SHIPPED" | grep -qx "$(default_level)"'
check "a cells pit-world or a custody list that drops the default level is caught" \
  'sed "s/^pit-world:.*/pit-world: \"elsewhere\"/" "$CELLS_SHIPPED" > "$mutated" &&
    [ "$(cells_world "$mutated")" != "$(default_level)" ] &&
    sed "s/^static-worlds:.*/static-worlds: [plots]/" "$CUSTODY_SHIPPED" > "$mutated" &&
    ! static_worlds "$mutated" | grep -qx "$(default_level)"'
printf '\n'
ran=$((PASSES + FAILURES - LIVE))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed\n' "$PASSES"

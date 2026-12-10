#!/usr/bin/env bash
# Self-test for start.sh, instance-b's start script (riftal-infra#348, #345,
# #1539).
# Runs it with /plugins, /data and /opt/pocketmine moved under a scratch root
# and php stubbed to record its arguments and the roster it was handed, so
# nothing boots. Needs neither Docker nor a built phar.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ONLY="$DIR/../instance-only"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=11
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# $1 the start script to run, $2 the phars built in instance-only, the rest
# environment assignments. The shared /plugins holds contracts.phar, as on the
# real stack, and instance-only every tracked config and start-instance.sh.
root="$work/boot"
# Every path under the shared /plugins and the content hash of each file, so
# an in-place overwrite shows as well as an added or removed name.
shared_state() { (cd "$root/plugins" && { find . ! -type f; find . -type f -exec sha256sum {} +; } | sort); }
boot() {
  local script="$1" phars="$2" phar
  shift 2
  rm -rf "$root"
  mkdir -p "$root/plugins/instance-only" "$root/data" "$root/pm" "$root/bin"
  : > "$root/plugins/contracts.phar"
  if [ -n "${source_folder:-}" ]; then
    mkdir -p "$root/plugins/$source_folder/src"
    : > "$root/plugins/$source_folder/plugin.yml"
  fi
  cp "$ONLY/RiftalRanks.config.yml" "$ONLY/RiftalEconomy.config.yml" "$ONLY/RiftalPlots.config.yml" \
    "$ONLY/RiftalGangs.config.yml" "$ONLY/RiftalCells.config.yml" "$ONLY/RiftalEffects.config.yml" \
    "$ONLY/RiftalItems.config.yml" \
    "$ONLY/render-config.sh" "$ONLY/RiftalMines.config.yml.template" "$root/plugins/instance-only/"
  for phar in $phars; do : > "$root/plugins/instance-only/$phar"; done
  if [ -n "${items:-}" ]; then
    : > "$root/plugins/RiftalItems.phar"
  fi
  local rewrite=(-e "s#/plugins#$root/plugins#g; s#/data#$root/data#g"
    -e "s#/opt/pocketmine#$root/pm#g; s#-user pocketmine#-user $(id -u)#g")
  sed "${rewrite[@]}" "$ONLY/start-instance.sh" > "$root/plugins/instance-only/start-instance.sh"
  sed "${rewrite[@]}" "$script" > "$root/start.sh"
  cat > "$root/bin/php" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$root/args"
for a; do case "\$a" in --plugins=*) ls "\${a#--plugins=}" > "$root/roster" ;; esac; done
EOF
  chmod +x "$root/bin/php"
  shared_state > "$root/before"
  env -i HOME="$work" PATH="$root/bin:$PATH" TMPDIR="$root" MYSQL_ROOT_PASSWORD=x "$@" \
    bash "$root/start.sh" > "$root/out" 2>&1 < /dev/null && [ -s "$root/args" ]
}
all="RiftalMines.phar RiftalRanks.phar RiftalEconomy.phar RiftalPlots.phar RiftalGangs.phar RiftalCells.phar RiftalEffects.phar"
economy_on_volume="$root/data/plugin_data/RiftalEconomy/config.yml"
# The logins instance-b is given.
logins=(RIFTAL_DB_PASSWORD_ECONOMY=pw RIFTAL_DB_PASSWORD_PLOTS=pw RIFTAL_DB_PASSWORD_EFFECTS=pw)
# Holds when the last boot handed php contracts.phar, RiftalEconomy.phar,
# RiftalEffects.phar and RiftalPlots.phar alone, with the tracked economy,
# effects and plots configs on the volume and no other plugin's.
instance_b_roster_only() {
  [ "$(cat "$root/roster")" = "$(printf '%s\n' RiftalEconomy.phar RiftalEffects.phar RiftalPlots.phar contracts.phar)" ] &&
    cmp -s "$ONLY/RiftalEconomy.config.yml" "$economy_on_volume" &&
    cmp -s "$ONLY/RiftalEffects.config.yml" "$root/data/plugin_data/RiftalEffects/config.yml" &&
    cmp -s "$ONLY/RiftalPlots.config.yml" "$root/data/plugin_data/RiftalPlots/config.yml" &&
    [ "$(ls "$root/data/plugin_data")" = "$(printf '%s\n' RiftalEconomy RiftalEffects RiftalPlots)" ]
}

printf '\n== instance-b loads RiftalEconomy, RiftalPlots and RiftalEffects beside the shared plugins and nothing else from instance-only\n'
check "with every instance-only phar built, the roster is the shared plugins and those three, their configs on the volume" \
  'boot "$DIR/start.sh" "$all" "${logins[@]}" && instance_b_roster_only'
sed 's#cp "\$only/start-instance.sh" #cp "$only"/* #' "$DIR/start.sh" > "$work/leaky.sh"
check "a start script that stages all of instance-only is caught" \
  '! cmp -s "$DIR/start.sh" "$work/leaky.sh" &&
    boot "$work/leaky.sh" "$all" "${logins[@]}" RIFTAL_DB_PASSWORD_RANKS=pw RIFTAL_DB_PASSWORD_MINES=pw RIFTAL_DB_PASSWORD_GANGS=pw RIFTAL_DB_PASSWORD_CELLS=pw && ! instance_b_roster_only'
check "with RiftalEconomy.phar built, an unset RIFTAL_DB_PASSWORD_ECONOMY stops the boot before php, naming it" \
  '! boot "$DIR/start.sh" "$all" RIFTAL_DB_PASSWORD_PLOTS=pw RIFTAL_DB_PASSWORD_EFFECTS=pw && [ ! -e "$root/args" ] && grep -q "RIFTAL_DB_PASSWORD_ECONOMY is not set" "$root/out"'
check "with RiftalPlots.phar built, an unset RIFTAL_DB_PASSWORD_PLOTS stops the boot before php, naming it" \
  '! boot "$DIR/start.sh" "$all" RIFTAL_DB_PASSWORD_ECONOMY=pw RIFTAL_DB_PASSWORD_EFFECTS=pw && [ ! -e "$root/args" ] && grep -q "RIFTAL_DB_PASSWORD_PLOTS is not set" "$root/out"'
check "with RiftalEffects.phar built, an unset RIFTAL_DB_PASSWORD_EFFECTS stops the boot before php, naming it" \
  '! boot "$DIR/start.sh" "$all" RIFTAL_DB_PASSWORD_ECONOMY=pw RIFTAL_DB_PASSWORD_PLOTS=pw && [ ! -e "$root/args" ] && grep -q "RIFTAL_DB_PASSWORD_EFFECTS is not set" "$root/out"'
check "without any of the three phars, the roster is the shared plugins alone and no password is needed" \
  'boot "$DIR/start.sh" "RiftalMines.phar RiftalRanks.phar" && [ "$(cat "$root/roster")" = contracts.phar ] &&
    [ ! -e "$root/data/plugin_data" ]'
check "with RiftalItems.phar at the top of the shared /plugins, its tracked config lands on instance-b's volume" \
  'items=1 boot "$DIR/start.sh" "$all" "${logins[@]}" RIFTAL_DB_PASSWORD_ITEMS=pw &&
    grep -qx RiftalItems.phar "$root/roster" && cmp -s "$ONLY/RiftalItems.config.yml" "$root/data/plugin_data/RiftalItems/config.yml"'
check "with RiftalItems.phar built, an unset RIFTAL_DB_PASSWORD_ITEMS stops instance-b before php, naming it" \
  '! items=1 boot "$DIR/start.sh" "$all" "${logins[@]}" && [ ! -e "$root/args" ] && grep -q "RIFTAL_DB_PASSWORD_ITEMS is not set" "$root/out"'
check "nothing is written into the shared /plugins" \
  'boot "$DIR/start.sh" "$all" "${logins[@]}" && shared_state | cmp -s - "$root/before"'
check "a source folder at the top of the shared /plugins joins the roster, instance-only does not" \
  'source_folder=Dev boot "$DIR/start.sh" "$all" "${logins[@]}" &&
    [ "$(cat "$root/roster")" = "$(printf "%s\n" Dev RiftalEconomy.phar RiftalEffects.phar RiftalPlots.phar contracts.phar)" ]'
check "the roster php gets is made outside /plugins" \
  'boot "$DIR/start.sh" "$all" "${logins[@]}" &&
    roster="$(sed -n "s/^--plugins=//p" "$root/args")" && [[ "$roster" == "$root"/* ]] &&
    [[ "$roster" != "$root/plugins"* ]]'

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed\n' "$PASSES"

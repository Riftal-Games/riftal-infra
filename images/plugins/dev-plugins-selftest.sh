#!/usr/bin/env bash
# Self-test for dev-plugins.sh. The names of the dev and test plugins are written
# out here, so one dropped from the list fails. Every file of the release
# allowlists and of start-release.sh's roster must pass the list, and every
# script plugin under images/plugins must be on one or the other. The copy of the
# list in deploy/riftal-deploy.sh must be the one here. DEV_PLUGIN_SCAN then
# reads real phars and scripts in the pinned core image.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
. "$ROOT/deploy/release-image.sh"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=12
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

missed=""
for name in RiftalDevBots.php RiftalDevFaults.php RiftalDevProofs.php RiftalDevPilot.php RiftalDevKit.php RiftalDevStage.php RiftalDevBots \
  RiftalCaptureHarness.php DesignBridge.phar DesignBridge designbridge.phar DESIGNBRIDGE.PHAR DevTools.phar \
  DevTools_v1.19.0.phar DevFaultsCustody.php DevFaultsContracts.php CaptureProbe.php HangProbe CustodyShutdownW.php; do
  dev_plugin "$name" || missed+=" $name"
done
[ -z "$missed" ] && pass "every dev plugin named in this test is on the list" || fail "not on the list:$missed"

eval "$(grep -E '^(ALWAYS|OPTIONAL|SCRIPTS)=\(' "$ROOT/images/release/start-release.sh")"
released=("${REQUIRED_PHARS[@]}" "${SHIPPED_PLUGINS[@]}" "$CAPTURE_SCRIPT" "${ALWAYS[@]}" "${OPTIONAL[@]}" "${SCRIPTS[@]}" RiftalContracts)
caught=""
for name in "${released[@]}"; do
  ! dev_plugin "$name" || caught+=" $name"
done
[ -z "$caught" ] && [ "${#released[@]}" -gt 40 ] \
  && pass "no plugin of the release allowlists or of the start command's roster is on the list" \
  || fail "the list would refuse the release roster (${#released[@]} names):$caught"

unsorted=""
scripts=0
while IFS= read -r path; do
  grep -qE '^ \* @name ' "$DIR/$path" || continue
  scripts=$((scripts + 1))
  dev_plugin "${path##*/}" || in_list "$path" "${SHIPPED_PLUGINS[@]}" "$CAPTURE_SCRIPT" || unsorted+=" $path"
done < <(git -C "$DIR" ls-files -- '*.php')
[ -z "$unsorted" ] && [ "$scripts" -gt 15 ] \
  && pass "each of the $scripts script plugins under images/plugins is shipped or on the list" \
  || fail "of $scripts script plugins, neither shipped nor on the list:$unsorted"

block() { sed -n '/^# dev-plugins begin$/,/^# dev-plugins end$/p' "$1"; }
[ "$(block "$DIR/dev-plugins.sh" | wc -l)" -gt 20 ] && diff <(block "$DIR/dev-plugins.sh") <(block "$ROOT/deploy/riftal-deploy.sh") \
  && pass "riftal-deploy.sh holds the same list and functions" \
  || fail "riftal-deploy.sh's copy of the list differs from dev-plugins.sh"

core_image
# $1 PHP that fills the folder in $d. Prints the scan of that folder and its
# exit status, both as one text.
scan() {
  docker run --rm -m 1g --cpus 1 --network none --entrypoint sh "$CORE_IMAGE" -c '
    php -d phar.readonly=0 -r "$1" && { php -r "$2" /tmp/p 2>&1; echo "exit $?"; }' sh '
    $d = "/tmp/p";
    mkdir($d);
    function phar(string $file, string $yml) : void{
      $phar = new Phar("/tmp/p/$file");
      $phar->addFromString("plugin.yml", $yml);
    }
    '"$1" "$DEV_PLUGIN_SCAN"
}
# $1 the case, $2 PHP for the folder, $3 the scan expected, $4 the matches expected.
scans() {
  local got matches
  got="$(scan "$2" || true)"
  matches="$(grep -v '^exit ' <<<"$got" | dev_plugin_matches || true)"
  if [ "$got" = "$3" ] && [ "$matches" = "$4" ]; then
    pass "$1"
  else
    fail "$1: scanned '$got', matched '$matches'"
  fi
}
scans "a phar is read by its plugin.yml name, whatever its file is called" \
  'phar("RiftalMines.phar", "name: DesignBridge\nversion: 1.0.0\n"); phar("RiftalLogo.phar", "name: RiftalLogo\n");' \
  $'RiftalLogo.phar\tRiftalLogo\nRiftalMines.phar\tDesignBridge\nexit 0' "RiftalMines.phar, which declares the name DesignBridge"
scans "a dev plugin's file name matches whatever name it declares" \
  'phar("DevTools.phar", "name: RiftalMines\n");' $'DevTools.phar\tRiftalMines\nexit 0' DevTools.phar
scans "a script is read by its @name line, in a block or on one line" \
  'file_put_contents("$d/a.php", "<?php\n/**\n * @name RiftalDevBots\n * @main x\n */\n"); file_put_contents("$d/b.php", "<?php\n/** @name RiftalDevFaults */\n");' \
  $'a.php\tRiftalDevBots\nb.php\tRiftalDevFaults\nexit 0' $'a.php, which declares the name RiftalDevBots\nb.php, which declares the name RiftalDevFaults'
scans "a script declaring the name RiftalDevKit is a dev plugin under a harmless file name" \
  'file_put_contents("$d/GiveItems.php", "<?php\n/**\n * @name RiftalDevKit\n * @main x\n */\n");' \
  $'GiveItems.php\tRiftalDevKit\nexit 0' "GiveItems.php, which declares the name RiftalDevKit"
scans "a file that is no phar fails the scan by name" \
  'file_put_contents("$d/RiftalMines.phar", "no phar"); phar("RiftalLogo.phar", "name: RiftalLogo\n");' \
  $'RiftalLogo.phar\tRiftalLogo\nRiftalMines.phar: its plugin name cannot be read\nexit 1' ""
scans "a script with no @name fails the scan by name" \
  'file_put_contents("$d/c.php", "<?php\n/**\n * @main x\n */\n");' $'c.php: its plugin name cannot be read\nexit 1' ""
scans "an empty folder fails the scan" '' $'no plugin can be listed in "/tmp/p"\nexit 1' ""
shipped="$(tar -C "$DIR" -cf - "${SHIPPED_PLUGINS[@]}" "$CAPTURE_SCRIPT" | docker run --rm -i -m 1g --cpus 1 --network none --entrypoint sh "$CORE_IMAGE" \
  -c 'mkdir /tmp/p && tar -xf - -C /tmp/p --no-same-owner && exec php -r "$1" /tmp/p' sh "$DEV_PLUGIN_SCAN" || true)"
[ "$(wc -l <<<"$shipped")" = $((${#SHIPPED_PLUGINS[@]} + 1)) ] && [ -z "$(dev_plugin_matches <<<"$shipped")" ] \
  && pass "the script plugins a release ships are read and none is a dev plugin" \
  || fail "the shipped script plugins scan as: $shipped"

ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed: dev plugins are told from release plugins by file and by declared name.\n' "$PASSES"

#!/usr/bin/env bash
# Self-test for level-venue.sh and its workflow. A stub docker, a stub toolkit
# and a stub release script stand in for the daemon, so it builds nothing and
# needs no engine. Each refusal is driven with an input that must be refused
# and a run that must pass, so a green result cannot be an empty check.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/level-venue.yml"
SCRIPT="$DIR/level-venue.sh"
FAILURES=0
pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PIN="$(tr -d '[:space:]' < "$ROOT/images/core-image.sha")"
OTHER_PIN="$(printf '%040d' 7)"
ID="sha256:$(printf 'a%.0s' $(seq 64))"
GAME="$(printf 'b%.0s' $(seq 40))"
OLD="$(printf '1%.0s' $(seq 64))"
NEW="$(printf '2%.0s' $(seq 64))"

mkdir -p "$TMP/bin" "$TMP/game/designbridge" "$TMP/plugins" "$TMP/phars" "$TMP/devtools/src"
printf 'phar' > "$TMP/plugins/DevTools.phar"
touch "$TMP/devtools/src/ConsoleScript.php"
printf 'name: RiftalCustody\n' > "$TMP/game/custody-plugin.yml"
mkdir "$TMP/game/custody"
cp "$TMP/game/custody-plugin.yml" "$TMP/game/custody/plugin.yml"
printf 'phar' > "$TMP/phars/custody.phar"

# The stub daemon's images are folders under $STUB_IMG named for the reference
# with / and : as _, each holding created, labels (key=value lines) and layers.
# image ls lists the file $STUB_IMG/list. A run of tar in a donor image prints
# the zone's folder under $STUB_DONOR_FS, and one that extracts into a volume
# writes under $STUB_VOLS.
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
args=("$@")
fmt=""
vol=""
image=""
rest=()
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    --format) fmt="${args[i + 1]}" ;;
    -v) vol="${args[i + 1]%%:*}" ;;
    --entrypoint) if [ "${args[i + 1]}" = tar ]; then image="${args[i + 2]}"; rest=("${args[@]:i + 3}"); fi ;;
  esac
done
ref="${*: -1}"
dir="$STUB_IMG/${ref//[\/:]/_}"
case "$1 $2" in
  "image inspect")
    case "$fmt" in
      '{{.Created}}') [ -f "$dir/created" ] && { cat "$dir/created"; exit 0; }; exit 1 ;;
      '{{json .RootFS.Layers}}') [ -f "$dir/layers" ] && { cat "$dir/layers"; exit 0; }; exit 1 ;;
      *'index .Config.Labels'*)
        key="${fmt#*\"}"; key="${key%%\"*}"
        [ -f "$dir/labels" ] || exit 1
        sed -n "s/^$key=//p" "$dir/labels"; exit 0 ;;
    esac
    if [[ "$ref" == "local-pocketmine-mp:$STUB_PIN" ]]; then printf '%s\n' "$STUB_ID"; exit 0; fi
    if [[ "$ref" == riftal*/pocketmine-mp:* ]]; then printf 'org.riftal.game-commit=x\n'; exit 0; fi
    exit 1 ;;
  "image ls") [ -f "$STUB_IMG/list" ] && cat "$STUB_IMG/list"; exit 0 ;;
  "volume inspect") exit 1 ;;
  "run --rm")
    [ -n "$image" ] || exit 0
    if [[ " ${rest[*]} " == *" -cf "* ]]; then
      [ -z "${STUB_COPY_FAIL:-}" ] || exit 1
      zone="${rest[1]##*/}"
      exec tar -C "$STUB_DONOR_FS/$zone" -cf - .
    fi
    mkdir -p "$STUB_VOLS/$vol"
    exec tar -xf - -C "$STUB_VOLS/$vol" ;;
esac
exit 0
STUB

cat > "$TMP/designer" <<'STUB'
#!/usr/bin/env bash
zone="$3"
printf 'build %s image=%s commit=%s\n' "$zone" "$DESIGNER_CORE_IMAGE" "$DESIGNER_DESIGNBRIDGE_COMMIT" >> "$STUB_LOG"
[ "${STUB_BREAK:-}" = "$zone" ] && exit 1
printf '{\n  "content_sha256": "%s",\n  "zone": "%s"\n}\n' "${STUB_BUILT_SHA:?}" "$zone" > "$LEVELS_DIR/$zone.lock.json"
STUB

cat > "$TMP/release" <<'STUB'
#!/usr/bin/env bash
printf 'release %s %s\n' "$GAME_COMMIT" "$(ls "$1")" >> "$STUB_LOG"
printf 'dated %s from %s\n' "$RELEASE_DATE" "$GRANTS_SQL" >> "$STUB_LOG"
printf 'ops image %s:t1 (sha256:%064d)\n' "${BACKUP_IMAGE:-riftal/backup}" 2
printf 'release image %s:t1 (sha256:%064d) built from local-pocketmine-mp:x\n' "${RELEASE_IMAGE:-riftal/pocketmine-mp}" 1
STUB
chmod +x "$TMP/bin/docker" "$TMP/designer"
# release-image.sh is committed without its exec bit, so the stub is too.
chmod -x "$TMP/release"

# $1 a case name, the rest the arguments of level-venue.sh. Fresh locks, an
# empty log, and the output in $TMP/out. Sets STATUS.
run_venue() {
  rm -rf "$TMP/levels"
  mkdir "$TMP/levels"
  for zone in lumber pit; do
    printf '{\n  "content_sha256": "%s",\n  "zone": "%s"\n}\n' "$OLD" "$zone" > "$TMP/levels/$zone.lock.json"
  done
  : > "$TMP/log"
  shift
  STATUS=0
  rm -rf "$TMP/vols"
  PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_PIN="$PIN" STUB_ID="$ID" STUB_BUILT_SHA="${BUILT:-$NEW}" \
    STUB_IMG="$TMP/img" STUB_DONOR_FS="$TMP/donorfs" STUB_VOLS="$TMP/vols" \
    LEVELS_DIR="$TMP/levels" GAME_DIR="$TMP/game" PLUGINS_DIR="$TMP/plugins" PHARS_DIR="$TMP/phars" \
    DESIGNER_CMD="$TMP/designer" RELEASE_SCRIPT="$TMP/release" GAME_COMMIT="${GAME_FOR_RUN:-$GAME}" RUNNER_NAME=runner-7 \
    GAME_MAIN_COMMIT="${MAIN_FOR_RUN-${GAME_FOR_RUN:-$GAME}}" \
    bash "$SCRIPT" "$@" > "$TMP/out" 2>&1 || STATUS=$?
}
expect() { # name, wanted status, pattern in output
  if [ "$STATUS" -eq "$2" ] && grep -q -- "$3" "$TMP/out"; then pass "$1"; else fail "$1 (status $STATUS)"; sed 's/^/  /' "$TMP/out"; fi
}
logged() { grep -q -- "$1" "$TMP/log"; }

run_venue x relock "$PIN" "$ID"
expect "relock builds on the pin and prints each new lock" 0 "$NEW"
logged "build lumber image=local-pocketmine-mp:$PIN commit=$GAME" && logged "build pit " && pass "every zone with a lock is built on the pinned tag" || fail "zones were not built on the pinned tag"
logged "^release " && fail "relock built a release" || pass "relock stops after printing the locks"
[ "$(lock_old=$(sed -n 's/.*"content_sha256": "\(.*\)",/\1/p' "$TMP/levels/pit.lock.json"); echo "$lock_old")" = "$OLD" ] && pass "committed locks are put back" || fail "committed locks were left rewritten"
logged "volume rm -f riftal_smoke_level_lumber riftal_smoke_levelbuild_lumber" && logged "rm -f -v riftal_smoke_levelbuild_pit" && pass "volumes and containers are removed on exit" || fail "cleanup did not run"
sed 's/--network none//g' "$TMP/log" | grep -q -- '--privileged\|--device\|--cap-add\|--network\|--pid\| -p ' && fail "a forbidden docker flag was used" || pass "no privileged, device, capability, network, pid or publish flag"

run_venue x relock "$OTHER_PIN" "$ID"
expect "an unknown pin tag is refused" 1 "is not on this daemon"
logged "^build" && fail "a build ran on an unknown pin" || pass "no build ran on an unknown pin"
run_venue x relock "$PIN" "sha256:$(printf 'c%.0s' $(seq 64))"
expect "a pin with another image id is refused" 1 "not the expected"
run_venue x relock "$PIN" "latest"
expect "a malformed image id is refused" 1 "is not sha256"
run_venue x bake "$PIN" "$ID"
expect "an unknown mode is refused" 2 "usage"
GAME_FOR_RUN=main run_venue x relock "$PIN" "$ID"
expect "a game commit that is not a sha is refused" 1 "GAME_COMMIT"

BUILT="$OLD" run_venue x release "$PIN" "$ID"
expect "release builds when every level matches its lock" 0 "tag riftal/pocketmine-mp:t1"
grep -q "^R sha256:0*1$" "$TMP/out" && grep -q "^B sha256:0*2$" "$TMP/out" && grep -q "^runner runner-7$" "$TMP/out" && grep -q "org.riftal.game-commit=x" "$TMP/out" && pass "release prints R, B, labels and the runner" || fail "release output is incomplete"
logged "^release $GAME RiftalCustody.phar" && pass "release gets the game commit and the phars named for their plugins" || fail "release script not called as expected"
# A filesystem that ignores modes cannot prove the stub is non-executable, so
# the call form is checked in the script as well.
[ -x "$TMP/release" ] && printf 'NOTE this filesystem keeps the exec bit, so only the call form proves the bash call
'
grep -q '^    bash "\$RELEASE_SCRIPT" ' "$SCRIPT" && pass "the release script is run through bash, not by its exec bit" || fail "the release script is called directly"

run_venue x release "$PIN" "$ID"
expect "release refuses a zone whose level differs from its lock" 1 "zone lumber rebuilt"
grep -q "zone pit rebuilt" "$TMP/out" && pass "every differing zone is named" || fail "pit was not named"
logged "^release " && fail "release built an image after a mismatch" || pass "no image is built after a mismatch"
logged "volume rm -f riftal_smoke_level_pit" && pass "volumes are removed after a refusal" || fail "no cleanup after a refusal"

run_venue x release "$OTHER_PIN" "$ID"
expect "release refuses a pin other than images/core-image.sha" 1 "merge the pin first"

BUILT="$OLD" MAIN_FOR_RUN="$(printf 'e%.0s' $(seq 40))" run_venue x release "$PIN" "$ID"
expect "release refuses a build behind riftal-game main's head" 1 "GAME_MAIN_COMMIT"
logged "^build" && fail "levels were built behind main's head" || pass "refused before any level is built when behind main"
for bad in "" main "${GAME^^}"; do
  BUILT="$OLD" MAIN_FOR_RUN="$bad" run_venue x release "$PIN" "$ID"
  expect "release refuses GAME_MAIN_COMMIT \"$bad\"" 1 "GAME_MAIN_COMMIT"
done
MAIN_FOR_RUN="" run_venue x relock "$PIN" "$ID"
expect "relock needs no GAME_MAIN_COMMIT" 0 "$NEW"

PREV="$(printf 'd%.0s' $(seq 40))"
mkdir -p "$TMP/game-prev/custody" "$TMP/phars-prev"
cp "$TMP/game/custody/plugin.yml" "$TMP/game-prev/custody/"
printf 'phar' > "$TMP/phars-prev/custody.phar"
# $1 PREV_GAME_COMMIT.
run_prev() {
  rm -f "$TMP/refs"
  BUILT="$OLD" PREV_GAME_COMMIT="$1" PREV_GAME_DIR="$TMP/game-prev" PREV_PHARS_DIR="$TMP/phars-prev" REFS_FILE="$TMP/refs" \
    run_venue x release "$PIN" "$ID"
}
run_prev "$PREV"
expect "release also builds N-1" 0 "riftal_smoke_prev/pocketmine-mp:t1"
logged "^release $PREV " && logged "from $TMP/game-prev/lib/resources/sql/grants.sql" && pass "N-1 is built from its own commit and tree" || fail "N-1 was not built from the previous tree"
[ "$(sed -n 's/^dated \([^ ]*\) .*/\1/p' "$TMP/log" | sort -u | wc -l)" -eq 1 ] && pass "N and N-1 carry one date" || fail "N and N-1 differ in date"
[ "$(tr '\n' ' ' < "$TMP/refs")" = "N_R=riftal/pocketmine-mp:t1 N_B=riftal/backup:t1 P_R=riftal_smoke_prev/pocketmine-mp:t1 P_B=riftal_smoke_prev/backup:t1 " ] && pass "the refs file names N and N-1" || fail "refs file: $(cat "$TMP/refs" 2>/dev/null)"
run_prev "$GAME"
expect "N-1 from the commit of N is refused" 1 "PREV_GAME_COMMIT"
logged "^build" && fail "levels were built before the refusal" || pass "refused before any level is built"
run_prev main
expect "an N-1 that is not a sha is refused" 1 "PREV_GAME_COMMIT"
REFS_FILE="$TMP/refs" run_venue x release "$PIN" "$ID"
expect "a partial N-1 definition is refused" 1 "PREV_GAME_COMMIT"

STUB_BREAK=pit run_venue x relock "$PIN" "$ID"
expect "a failed build fails the run" 1 ""
logged "volume rm -f riftal_smoke_level_pit" && pass "volumes are removed after a failed build" || fail "no cleanup after a failed build"

# The plugin.yml names riftal-game has, one folder each; lib has no plugin.yml.
real="accounts:RiftalAccounts anvil:RiftalAnvil cells:RiftalCells contracts:RiftalContracts custody:RiftalCustody
designbridge:DesignBridge economy:RiftalEconomy effects:RiftalEffects enchants:RiftalEnchants
feedback:RiftalFeedback gangs:RiftalGangs logo:RiftalLogo
items:RiftalItems mines:RiftalMines plots:RiftalPlots ranks:RiftalRanks rares:RiftalRares riots:RiftalRiots
welcome:RiftalWelcome"
mkdir -p "$TMP/real/game" "$TMP/real/phars"
for pair in $real lib:; do
  folder="${pair%%:*}"
  mkdir -p "$TMP/real/game/$folder"
  [ -n "${pair#*:}" ] && printf 'name: %s\n' "${pair#*:}" > "$TMP/real/game/$folder/plugin.yml"
  printf 'phar' > "$TMP/real/phars/$folder.phar"
done
got="$(GAME_DIR="$TMP/real/game" PHARS_DIR="$TMP/real/phars" bash -c '. "$1"; name_phars; ls "$PHARS_DIR/named"' _ "$SCRIPT" | tr '\n' ' ')"
want="DesignBridge.phar RiftalAccounts.phar RiftalAnvil.phar RiftalCells.phar RiftalCustody.phar RiftalEconomy.phar RiftalEffects.phar RiftalEnchants.phar RiftalFeedback.phar RiftalGangs.phar RiftalItems.phar RiftalLogo.phar RiftalMines.phar RiftalPlots.phar RiftalRanks.phar RiftalRares.phar RiftalRiots.phar RiftalWelcome.phar contracts.phar "
[ "$got" = "$want" ] && pass "phars are named for their plugins, contracts.phar for the contracts folder, lib skipped" || fail "named phars: $got"
missing=""
for name in RiftalCustody RiftalAccounts contracts RiftalEffects RiftalMines RiftalRanks RiftalCells RiftalEconomy RiftalGangs RiftalRiots RiftalPlots RiftalAnvil RiftalLogo RiftalItems RiftalRares RiftalWelcome RiftalEnchants RiftalFeedback; do
  [[ " $got " == *" $name.phar "* ]] || missing+=" $name.phar"
done
[ -z "$missing" ] && pass "the eighteen phars release-image.sh requires are all produced" || fail "missing${missing}"

rm "$TMP/plugins/DevTools.phar"
run_venue x relock "$PIN" "$ID"
expect "a missing DevTools source is refused" 1 "holds no src/ConsoleScript.php"
DEVTOOLS_SRC="$TMP/devtools" run_venue x relock "$PIN" "$ID"
expect "DevTools.phar is built when absent" 0 "$NEW"
logged "run --rm -m 1g --cpus 1 -v $TMP/devtools:/src:ro .* local-pocketmine-mp:$PIN php" && pass "DevTools runs --rm under a memory and CPU cap on the pinned tag" || fail "DevTools build flags"

sha="$(bash "$SCRIPT" game-commit "$WORKFLOW")"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] && pass "the workflow pins one riftal-game commit" || fail "workflow game commit is \"$sha\""
printf '      - uses: actions/checkout@x\n        with:\n          repository: Riftal-Games/riftal-game\n          ref: main\n' > "$TMP/unpinned.yml"
[ -z "$(bash "$SCRIPT" game-commit "$TMP/unpinned.yml")" ] && pass "a branch is not read as a commit" || fail "a branch was read as a commit"
printf '      - uses: actions/checkout@x\n        with:\n          repository: Riftal-Games/PocketMine-MP\n          ref: %s\n' "$sha" > "$TMP/other.yml"
[ -z "$(bash "$SCRIPT" game-commit "$TMP/other.yml")" ] && pass "another repository's pin is not read as riftal-game's" || fail "another repository's pin was read"
printf '      - uses: actions/checkout@x\n        with:\n          ref: %s\n          repository: Riftal-Games/riftal-game\n' "$sha" > "$TMP/reordered.yml"
[ "$(bash "$SCRIPT" game-commit "$TMP/reordered.yml")" = "$sha" ] && pass "the pin is read whichever order ref and repository come in" || fail "a reordered step was not read"
printf '      - uses: actions/checkout@x\n        with:\n          repository: Riftal-Games/riftal-game\n          ref: %s\n' "${sha^^}" > "$TMP/upper.yml"
[ -z "$(bash "$SCRIPT" game-commit "$TMP/upper.yml")" ] && pass "an uppercase sha is not read as a commit" || fail "an uppercase sha was read"

# A release from a named game commit.
NAMED="$(printf 'c%.0s' $(seq 40))"
# $1 mode, $2 the game_commit input. Sets STATUS and leaves the output in $TMP/out.
resolve() {
  STATUS=0
  bash "$SCRIPT" resolve-commit "$WORKFLOW" "$1" "$2" > "$TMP/out" 2>&1 || STATUS=$?
}
resolve release ""
[ "$STATUS" -eq 0 ] && [ "$(cat "$TMP/out")" = "$sha" ] && pass "an empty game_commit builds the pinned commit" || fail "an empty game_commit gave: $(cat "$TMP/out")"
resolve relock ""
[ "$STATUS" -eq 0 ] && [ "$(cat "$TMP/out")" = "$sha" ] && pass "a relock with an empty game_commit builds the pinned commit" || fail "a relock gave: $(cat "$TMP/out")"
resolve release "$NAMED"
[ "$STATUS" -eq 0 ] && [ "$(cat "$TMP/out")" = "$NAMED" ] && pass "a game_commit is the commit built, not the pin" || fail "a game_commit gave: $(cat "$TMP/out")"
for bad in main "${NAMED^^}" "${NAMED:0:39}" "${NAMED}c" " $NAMED" "$NAMED " "$NAMED"$'\n' '$(id)' "${NAMED:0:39}g" "0x${NAMED:2}"; do
  resolve release "$bad"
  [ "$STATUS" -eq 1 ] && grep -q 'is not a full 40-character lowercase riftal-game sha' "$TMP/out" && pass "game_commit '${bad//$'\n'/\\n}' is refused" || fail "game_commit '$bad' was accepted: $(cat "$TMP/out")"
done
resolve relock "$NAMED"
[ "$STATUS" -eq 1 ] && grep -q 'game_commit names the commit of a release' "$TMP/out" && pass "a relock with a game_commit is refused" || fail "a relock took a game_commit"
printf '      - uses: actions/checkout@x\n        with:\n          repository: Riftal-Games/riftal-game\n          ref: main\n' > "$TMP/unpinned.yml"
STATUS=0
bash "$SCRIPT" resolve-commit "$TMP/unpinned.yml" release "" > "$TMP/out" 2>&1 || STATUS=$?
[ "$STATUS" -eq 1 ] && grep -q 'no riftal-game commit is pinned' "$TMP/out" && pass "an empty game_commit with no pin is refused" || fail "no pin and no input was accepted"
bash "$SCRIPT" resolve-commit "$TMP/unpinned.yml" release "$NAMED" > "$TMP/out" 2>&1 && [ "$(cat "$TMP/out")" = "$NAMED" ] && pass "a game_commit needs no pin in the workflow" || fail "a game_commit needed a pin"

# The commit resolved is the one the build stamps into the locks and the release image.
printf 'phar' > "$TMP/plugins/DevTools.phar"
resolve release "$NAMED"
GAME_FOR_RUN="$(cat "$TMP/out")" BUILT="$OLD" run_venue x release "$PIN" "$ID"
expect "a release builds from the named commit" 0 "tag riftal/pocketmine-mp:t1"
logged "^release $NAMED " && logged "build lumber image=local-pocketmine-mp:$PIN commit=$NAMED" && ! logged "$sha" && pass "the named commit, not the pin, reaches the levels and the release image" || fail "the build did not use the named commit"
GAME_FOR_RUN="$NAMED" MAIN_FOR_RUN="$sha" BUILT="$OLD" run_venue x release "$PIN" "$ID"
expect "a release refuses a dispatcher's main head that is not the named commit" 1 "GAME_MAIN_COMMIT"

# $1 a riftal-game tree, $2 a snapshot. Sets STATUS.
snapshot() {
  STATUS=0
  bash "$SCRIPT" check-snapshot "$@" > "$TMP/out" 2>&1 || STATUS=$?
}
plugins="$(sed -n 's/^plugins=(\(.*\))$/\1/p' "$ROOT/images/refresh-riftal-game-snapshot.sh")"
[ "$(sed -n 's/^SNAPSHOT_PLUGINS=(\(.*\))$/\1/p' "$SCRIPT")" = "$plugins" ] && [ -n "$plugins" ] && pass "the compared configs are the ones the refresh script copies" || fail "SNAPSHOT_PLUGINS is not the refresh script's list"
rm -rf "$TMP/snap" "$TMP/gtree"
mkdir "$TMP/snap" "$TMP/gtree"
for plugin in $plugins; do
  mkdir -p "$TMP/snap/$plugin/resources" "$TMP/gtree/$plugin/resources"
  printf 'cost: 10\n' > "$TMP/snap/$plugin/resources/config.yml"
  cp "$TMP/snap/$plugin/resources/config.yml" "$TMP/gtree/$plugin/resources/config.yml"
done
snapshot "$TMP/gtree" "$TMP/snap"
[ "$STATUS" -eq 0 ] && grep -q 'shipped configs equal' "$TMP/out" && pass "a tree whose configs equal the snapshot passes" || fail "an equal tree was refused: $(cat "$TMP/out")"
printf 'cost: 11\n' > "$TMP/gtree/mines/resources/config.yml"
snapshot "$TMP/gtree" "$TMP/snap"
[ "$STATUS" -eq 1 ] && grep -q 'mines/resources/config.yml differs' "$TMP/out" && ! grep -q 'ranks/resources/config.yml differs' "$TMP/out" && grep -q 'refresh the snapshot' "$TMP/out" && pass "a config that differs is refused, naming it and only it" || fail "a differing config was not refused: $(cat "$TMP/out")"
printf 'cost: 10\n' > "$TMP/gtree/mines/resources/config.yml"
rm "$TMP/gtree/custody/resources/config.yml"
snapshot "$TMP/gtree" "$TMP/snap"
[ "$STATUS" -eq 1 ] && grep -q 'riftal-game holds no custody/resources/config.yml' "$TMP/out" && pass "a config riftal-game lacks is refused" || fail "a missing config was accepted"
printf 'cost: 10\n' > "$TMP/gtree/custody/resources/config.yml"
rm "$TMP/snap/plots/resources/config.yml"
snapshot "$TMP/gtree" "$TMP/snap"
[ "$STATUS" -eq 1 ] && grep -q 'plots/resources/config.yml differs' "$TMP/out" && pass "a config the snapshot lacks is refused" || fail "a config missing from the snapshot was accepted"
printf 'cost: 10\n' > "$TMP/snap/plots/resources/config.yml"
printf 'cost: 10\r\n' > "$TMP/gtree/plots/resources/config.yml"
snapshot "$TMP/gtree" "$TMP/snap"
[ "$STATUS" -eq 1 ] && pass "a config that differs only in a line ending is refused" || fail "a line ending difference was accepted"
rm -rf "$TMP/real-copy"
mkdir "$TMP/real-copy"
cp -R "$ROOT/images/riftal-game-snapshot/." "$TMP/real-copy/"
snapshot "$TMP/real-copy"
[ "$STATUS" -eq 0 ] && pass "the committed snapshot passes against a copy of itself" || fail "the committed snapshot is incomplete: $(cat "$TMP/out")"
printf 'x\n' >> "$TMP/real-copy/ranks/resources/config.yml"
snapshot "$TMP/real-copy"
[ "$STATUS" -eq 1 ] && grep -q 'ranks/resources/config.yml differs' "$TMP/out" && pass "the default snapshot is the committed one" || fail "the default snapshot was not read"

# $1 the commit, $2 main's head as read. Sets STATUS.
head_check() {
  STATUS=0
  bash "$SCRIPT" check-head "$@" > "$TMP/out" 2>&1 || STATUS=$?
}
head_check "$NAMED" "$NAMED"
[ "$STATUS" -eq 0 ] && grep -q 'is riftal-game main.s head' "$TMP/out" && pass "a commit equal to main's head passes" || fail "main's head was refused"
head_check "$NAMED" "$sha"
[ "$STATUS" -eq 1 ] && grep -q 'is not riftal-game main.s head' "$TMP/out" && pass "a commit behind main's head is refused" || fail "a stale commit was accepted"
head_check "$NAMED" ""
[ "$STATUS" -eq 0 ] && grep -q 'could not read riftal-game main.s head; only the dispatcher.s check' "$TMP/out" && pass "an unreadable main leaves the dispatcher's check, said in the log" || fail "an unreadable main was not reported"
head_check "$NAMED"
[ "$STATUS" -eq 0 ] && grep -q 'could not read' "$TMP/out" && pass "a missing head argument is an unreadable main" || fail "a missing head argument was refused"
head_check "$NAMED" "refs/heads/main"
[ "$STATUS" -eq 1 ] && pass "a head that is not a sha is refused" || fail "a malformed head was accepted"

for label in "" release riftal-infra_6 a.b-c; do
  bash "$SCRIPT" check-label "$label" >/dev/null 2>&1 && pass "runner label '$label' is accepted" || fail "runner label '$label' was refused"
done
for label in 'a b' 'a","b' 'x]' "$(printf 'a%.0s' $(seq 65))" 'a${{ b }}'; do
  bash "$SCRIPT" check-label "$label" >/dev/null 2>&1 && fail "runner label '$label' was accepted" || pass "runner label '$label' is refused"
done

# A relock may leave main for one committed zone and for nothing else.
# Prints the shell text of the workflow's first step.
first_step_body() {
  awk '
    /- name: Only main builds levels/ { found = 1; next }
    found && /^        run: \|/ { body = 1; next }
    body && /^          / { sub(/^          /, ""); print; next }
    body { exit }
  ' "$WORKFLOW"
}
FIRST_STEP="$(first_step_body)"
[ -n "$FIRST_STEP" ] && pass "the first step's script is read out of the workflow" || fail "the first step's script is empty"
# $1 the ref, $2 the mode, $3 the zone, $4 the runner_label. Sets STATUS and leaves the output in $TMP/out.
first_step() {
  STATUS=0
  REF="$1" MODE="$2" ZONE="$3" LABEL="${4:-}" bash -c "$FIRST_STEP" > "$TMP/out" 2>&1 || STATUS=$?
}
first_step refs/heads/main relock ""
[ "$STATUS" -eq 0 ] && pass "a relock on main without a zone is accepted" || fail "a relock on main was refused: $(cat "$TMP/out")"
first_step refs/heads/main release ""
[ "$STATUS" -eq 0 ] && pass "a release on main is accepted" || fail "a release on main was refused: $(cat "$TMP/out")"
first_step refs/heads/main relock plots
[ "$STATUS" -eq 0 ] && pass "a relock of one zone on main is accepted" || fail "a relock of a zone on main was refused: $(cat "$TMP/out")"
first_step refs/heads/main release plots
[ "$STATUS" -eq 1 ] && grep -q 'a zone is for a relock' "$TMP/out" && pass "a release with a zone is refused, on main too" || fail "a release with a zone was accepted"
first_step refs/heads/infra/1-x release ""
[ "$STATUS" -eq 1 ] && grep -q 'release runs on main' "$TMP/out" && pass "a release on a branch is refused" || fail "a release on a branch was accepted: $(cat "$TMP/out")"
first_step refs/heads/infra/1-x relock ""
[ "$STATUS" -eq 1 ] && grep -q 'needs a zone' "$TMP/out" && pass "a relock on a branch without a zone is refused" || fail "a relock on a branch without a zone was accepted: $(cat "$TMP/out")"
first_step refs/tags/v1 relock ""
[ "$STATUS" -eq 1 ] && pass "a relock on a tag without a zone is refused" || fail "a relock on a tag was accepted"
first_step refs/heads/main relock "" riftal-infra_6
[ "$STATUS" -eq 0 ] && pass "a runner_label on main is accepted" || fail "a runner_label on main was refused: $(cat "$TMP/out")"
first_step refs/heads/infra/1-x relock plots riftal-infra_6
[ "$STATUS" -eq 1 ] && grep -q 'a runner_label is for main' "$TMP/out" && pass "a runner_label on a branch is refused, so the dispatcher is told" || fail "a runner_label on a branch was accepted: $(cat "$TMP/out")"
first_step refs/heads/infra/1-x relock plots
[ "$STATUS" -eq 0 ] && pass "a relock of one zone on a branch is accepted" || fail "a relock of a zone on a branch was refused: $(cat "$TMP/out")"
for bad in 'Plots' 'a b' 'plots;id' '$(id)' '../plots' 'plots/x' '*' "$(printf 'a%.0s' $(seq 33))"; do
  first_step refs/heads/infra/1-x relock "$bad"
  [ "$STATUS" -eq 1 ] && grep -q 'the zone input is not a zone name' "$TMP/out" && pass "zone '$bad' is refused on a branch" || fail "zone '$bad' was accepted on a branch"
done
# A refused value is never written to the log, where a line of its own that starts with :: is a workflow command.
first_step refs/heads/infra/1-x relock $'x\n::warning::injected'
[ "$STATUS" -eq 1 ] && ! grep -q 'injected' "$TMP/out" && pass "a refused zone is not echoed by the first step" || fail "the first step echoed a refused zone: $(cat "$TMP/out")"

# The first step is the first of the venue job and comes before every step that
# holds the riftal-game read key, which only the venue job's checkouts use.
CODE_EARLY="$(grep -v '^ *#' "$WORKFLOW")"
PUSH_JOB_EARLY="$(sed -n '/^  push:/,$p' <<<"$CODE_EARLY")"
first_line="$(grep -n '^      - ' <<<"$CODE_EARLY" | head -1)"
[[ "$first_line" == *'name: Only main builds levels' ]] && pass "refusing a branch is the first step of the venue job" || fail "the first step of the venue job is: $first_line"
grep -q 'REF: \${{ github.ref }}' "$WORKFLOW" && grep -q 'MODE: \${{ inputs.mode }}' "$WORKFLOW" && grep -q 'ZONE: \${{ inputs.zone }}' "$WORKFLOW" && pass "the first step reads the ref, the mode and the zone as environment values" || fail "the first step does not read the ref, the mode and the zone"
first_step_line="$(grep -n 'name: Only main builds levels' "$WORKFLOW" | cut -d: -f1 || true)"
zone_step_line="$(grep -n 'name: The zone has a committed lock' "$WORKFLOW" | cut -d: -f1 || true)"
first_key_line="$(grep -n 'secrets\.RIFTAL_GAME_READ_KEY' "$WORKFLOW" | head -1 | cut -d: -f1 || true)"
[ -n "$first_step_line" ] && [ -n "$zone_step_line" ] && [ -n "$first_key_line" ] && [ "$first_step_line" -lt "$zone_step_line" ] && [ "$zone_step_line" -lt "$first_key_line" ] \
  && pass "the committed-zone check comes before the first use of the read key" || fail "the zone check does not precede the first use of the read key"
sed -n '/name: The zone has a committed lock/,/run:/p' "$WORKFLOW" | grep -q "if: inputs.zone != ''" && grep -q 'run: bash deploy/level-venue.sh check-zone "\$ZONE"' "$WORKFLOW" && pass "a given zone is checked against the committed locks" || fail "the zone check step is missing"
[ "$(grep -c 'secrets\.' "$WORKFLOW")" -eq "$(grep -c 'secrets\.RIFTAL_GAME_READ_KEY' "$WORKFLOW")" ] && [ "$(grep -c 'secrets\.' <<<"$PUSH_JOB_EARLY")" -eq 0 ] \
  && pass "the read key is the only secret and the push job names none" || fail "the workflow names a secret other than the read key, or the push job names one"
grep -q '^    needs: venue$' <<<"$PUSH_JOB_EARLY" && ! grep -q 'zone' <<<"$PUSH_JOB_EARLY" && pass "the push job waits for the venue job, whose first step refuses a branch, and takes no zone" || fail "the push job does not wait for the venue job, or reads a zone"
[ "$(sed -n '1,/^jobs:/p' <<<"$CODE_EARLY" | grep -c 'permissions:')" -eq 1 ] && sed -n '/^permissions:/,/^$/p' <<<"$CODE_EARLY" | grep -q '^  contents: read$' && ! sed -n '/^permissions:/,/^$/p' <<<"$CODE_EARLY" | grep -q 'write' && pass "the workflow's permissions stay contents: read" || fail "the workflow's permissions are not contents: read alone"

[ "$(grep -c "runs-on: \${{ fromJSON(format('\[\"self-hosted\",\"linux\",\"{0}\"\]', github.ref == 'refs/heads/main' && inputs.runner_label || 'riftal')) }}" "$WORKFLOW")" -eq 2 ] && [ "$(grep -c 'runs-on:' "$WORKFLOW")" -eq 2 ] && pass "both jobs run on the riftal runners, and a runner_label counts only on main" || fail "a job's runs-on honours runner_label off main"
group_line="$(grep '^  group: ' "$WORKFLOW")"
[ "$(grep -c '^  group: ' "$WORKFLOW")" -eq 1 ] && [ "$group_line" = "  group: \${{ github.ref == 'refs/heads/main' && 'level-venue' || format('level-venue-{0}', github.ref) }}" ] && pass "main has the group level-venue and every other ref a group of its own" || fail "the concurrency group is not keyed by ref: $group_line"
# The group the expression gives a ref, read from the workflow's own literals: the one after && for main, the format's for the rest.
main_group="$(sed -n "s/.*refs\/heads\/main' && '\([^']*\)' || format.*/\1/p" <<<"$group_line")"
branch_format="$(sed -n "s/.*|| format('\([^']*\)', github.ref.*/\1/p" <<<"$group_line")"
for ref in refs/heads/infra/1-x refs/heads/main2 refs/heads/level-venue refs/heads/ refs/tags/main; do
  branch_group="${branch_format//\{0\}/$ref}"
  [ -n "$main_group" ] && [ -n "$branch_group" ] && [ "$branch_group" != "$main_group" ] && pass "$ref is not in main's group" || fail "$ref is in main's group '$main_group'"
done
grep -q 'cancel-in-progress: false' "$WORKFLOW" && pass "a queued run is never cancelled by a newer one starting" || fail "cancel-in-progress is not false"

rm -rf "$TMP/zlevels"
mkdir "$TMP/zlevels"
for zone in lumber pit; do
  printf '{}\n' > "$TMP/zlevels/$zone.lock.json"
done
# $1 the zone input. Sets STATUS.
check_zone_run() {
  STATUS=0
  LEVELS_DIR="$TMP/zlevels" bash "$SCRIPT" check-zone "$1" > "$TMP/out" 2>&1 || STATUS=$?
}
check_zone_run pit
[ "$STATUS" -eq 0 ] && pass "a zone with a committed lock is accepted" || fail "a committed zone was refused: $(cat "$TMP/out")"
check_zone_run plots
[ "$STATUS" -eq 1 ] && grep -q 'zone "plots" has no lock' "$TMP/out" && pass "a zone with no committed lock is refused" || fail "an unknown zone was accepted: $(cat "$TMP/out")"
for bad in "" '*' 'pit ' 'pi' 'lumber.lock' 'pit;lumber' '../zlevels/pit'; do
  check_zone_run "$bad"
  [ "$STATUS" -eq 1 ] && pass "zone '$bad' is refused by the script" || fail "zone '$bad' was accepted by the script"
done
check_zone_run $'x\n::warning::injected'
[ "$STATUS" -eq 1 ] && ! grep -q 'injected' "$TMP/out" && pass "a refused zone is not echoed by the script" || fail "the script echoed a refused zone: $(cat "$TMP/out")"
ZONE=pit run_venue x relock "$PIN" "$ID"
expect "a relock with a zone builds that zone and prints its lock" 0 "designer/levels/pit.lock.json"
logged "^build pit " && ! logged "^build lumber" && ! grep -q 'designer/levels/lumber.lock.json' "$TMP/out" && pass "only the named zone is built and printed" || fail "a zone other than the named one was built or printed"
logged "volume rm -f riftal_smoke_level_pit" && ! logged "riftal_smoke_level_lumber" && pass "only the named zone's volumes are removed" || fail "cleanup names a zone that was not built"
[ "$(sed -n 's/.*"content_sha256": "\(.*\)",/\1/p' "$TMP/levels/pit.lock.json")" = "$OLD" ] && pass "the committed lock is put back after a zone relock" || fail "a zone relock left its lock rewritten"
ZONE=plots run_venue x relock "$PIN" "$ID"
expect "a relock of an unknown zone is refused" 1 'zone "plots" has no lock'
logged "^build" && fail "a zone with no lock was built" || pass "no level is built for an unknown zone"
ZONE=pit run_venue x release "$PIN" "$ID"
expect "a release with a zone is refused" 1 "a zone is for a relock"
logged "^build\|^release" && fail "a release with a zone built something" || pass "nothing is built for a release with a zone"

# Copying a level out of the last release image.
G_DONOR="$(printf 'f%.0s' $(seq 40))"
I_DONOR="$(printf '9%.0s' $(seq 40))"
I_BUILT="$(printf '8%.0s' $(seq 40))"
T_A="$(printf '3%.0s' $(seq 40))"
T_B="$(printf '4%.0s' $(seq 40))"
T_C="$(printf '5%.0s' $(seq 40))"
DONOR=riftal/pocketmine-mp:donor
img_dir() { printf '%s/img/%s' "$TMP" "${1//[\/:]/_}"; }
declare -A TREE
# Fresh level folders as a release image holds them, each with a manifest that
# names the lock's content and the folder's own tree hash.
std_fs() {
  local zone d
  rm -rf "$TMP/donorfs"
  for zone in lumber pit; do
    d="$TMP/donorfs/$zone"
    mkdir -p "$d/db"
    printf 'level %s\n' "$zone" > "$d/level.dat"
    printf 'table %s\n' "$zone" > "$d/db/000001.ldb"
    TREE[$zone]="$(bash -c '. "$1"; tree_sha256 "$2"' _ "$SCRIPT" "$d")"
    printf '{\n  "content_sha256": "%s",\n  "tree_sha256": "%s"\n}\n' "$OLD" "${TREE[$zone]}" > "$d/level-manifest.json"
  done
}
# $1 a tag, $2 its created time, $3 its layers.
std_image() {
  local d
  d="$(img_dir "$1")"
  rm -rf "$d"
  mkdir -p "$d"
  printf '%s\n' "$2" > "$d/created"
  printf '%s\n' "$3" > "$d/layers"
  printf 'org.riftal.core-image=local-pocketmine-mp:%s\norg.riftal.game-commit=%s\norg.riftal.infra-commit=%s\norg.riftal.levels=lumber=%s:%s,pit=%s:%s\n' \
    "$PIN" "$G_DONOR" "$I_DONOR" "$OLD" "${TREE[lumber]}" "$OLD" "${TREE[pit]}" > "$d/labels"
}
# The pinned core image and one release image built on it, newest on the daemon.
std_donor() {
  std_fs
  rm -rf "$TMP/img"
  mkdir -p "$(img_dir "local-pocketmine-mp:$PIN")"
  printf '["sha256:aa","sha256:bb"]\n' > "$(img_dir "local-pocketmine-mp:$PIN")/layers"
  std_image "$DONOR" 2026-12-15T20:00:00Z '["sha256:aa","sha256:bb","sha256:cc"]'
  printf '%s\n' "$DONOR" > "$TMP/img/list"
}
fp() { printf '%s designbridge=%s lib/src/RiftalGames/Lib/Block=%s mines/resources/worlds=%s mines-worlds=%s' "$1" "$2" "$3" "${4:-$T_C}" "${5:-$T_B}"; }
GN="$(fp "$GAME" "$T_A" "$T_B")"
GT="$(fp "$G_DONOR" "$T_A" "$T_B")"
IN="$I_BUILT designer-shared=$T_C zone-lumber=$T_A zone-pit=$T_B"
IT="$I_DONOR designer-shared=$T_C zone-lumber=$T_A zone-pit=$T_B"
# Runs a release that matches every lock, with the trees GN, GT, IN and IT.
reuse_run() {
  BUILT="$OLD" REUSE_GAME_NOW="$GN" REUSE_GAME_THEN="$GT" REUSE_INFRA_NOW="$IN" REUSE_INFRA_THEN="$IT" \
    run_venue x release "$PIN" "$ID"
}
has() { grep -qF -- "$1" "$TMP/out"; }
# $1 a case. Both zones were built, and no level was copied out of the image.
all_built() {
  has "zone lumber: built, $2" && has "zone pit: built, $2" && logged "^build lumber" && logged "^build pit " && ! has "copied from" \
    && pass "$1" || fail "$1: $(cat "$TMP/out")"
}

std_donor
reuse_run
expect "every level is copied when none of the four inputs changed" 0 "zone pit: copied from $DONOR"
has "zone lumber: copied from $DONOR" && ! logged "^build" && pass "no level is built" || fail "a level was built: $(cat "$TMP/out")"
diff -r "$TMP/donorfs/pit" "$TMP/vols/riftal_smoke_level_pit" >/dev/null && diff -r "$TMP/donorfs/lumber" "$TMP/vols/riftal_smoke_level_lumber" >/dev/null \
  && pass "each build volume holds the donor's level folder byte for byte, manifest included" || fail "a build volume differs from the donor's level"
logged "^release $GAME " && pass "the release image is then built from the copied volumes" || fail "no release followed the copies"
logged "run --rm -m 1g --cpus 1 --network none --entrypoint tar $DONOR " && logged "run --rm -i -m 1g --cpus 1 --network none -v riftal_smoke_level_pit:/data --entrypoint tar local-pocketmine-mp:$PIN " \
  && pass "the donor is read and the volume written under caps and without a network, on the pinned core image" || fail "the copy containers have other flags"
rm "$TMP/plugins/DevTools.phar"
reuse_run
expect "a release that copies every level needs no DevTools source" 0 "zone pit: copied from"
printf 'phar' > "$TMP/plugins/DevTools.phar"

std_donor
sed -i "s/lumber=$OLD:/lumber=$NEW:/" "$(img_dir "$DONOR")/labels"
reuse_run
expect "a lock that differs from the image's level builds that zone alone" 0 "zone lumber: built, its lock holds content_sha256 $OLD and $DONOR holds $NEW"
has "zone pit: copied from $DONOR" && logged "^build lumber" && ! logged "^build pit " && pass "the other zone is still copied" || fail "the other zone was not copied: $(cat "$TMP/out")"

std_donor
sed -i "s|^org.riftal.core-image=.*|org.riftal.core-image=local-pocketmine-mp:$OTHER_PIN|" "$(img_dir "$DONOR")/labels"
reuse_run
all_built "an image built on another core image is not copied from" "$DONOR was built on core image local-pocketmine-mp:$OTHER_PIN, not the pinned local-pocketmine-mp:$PIN"
std_donor
printf '["sha256:aa","sha256:xx","sha256:cc"]\n' > "$(img_dir "$DONOR")/layers"
reuse_run
all_built "an image that does not sit on the pinned image's layers is not copied from, whatever its label says" "$DONOR is not built on the layers of the pinned"
std_donor
rm "$(img_dir "local-pocketmine-mp:$PIN")/layers"
reuse_run
all_built "a pinned image whose layers cannot be read copies nothing" "$DONOR is not built on the layers of the pinned"

std_donor
GT="$(fp "$G_DONOR" "$T_C" "$T_B")" reuse_run
all_built "a changed designbridge tree builds every zone" "riftal-game designbridge differs between $G_DONOR and $GAME"
std_donor
GT="$(fp "$G_DONOR" "$T_A" "$T_C")" reuse_run
all_built "a changed lib Block tree builds every zone, and names it alone" "riftal-game lib/src/RiftalGames/Lib/Block differs between"
! has "designbridge differs" && pass "only the changed path is named" || fail "an unchanged path was named"
std_donor
GT="$(fp "$G_DONOR" "$T_A" "$T_B" "$T_A")" reuse_run
all_built "a changed mine fragment builds every zone, and names it alone" "riftal-game mines/resources/worlds differs between $G_DONOR and $GAME"
! has "mines-worlds differs" && pass "the unchanged worlds list is not named" || fail "an unchanged worlds list was named"
std_donor
GT="$(fp "$G_DONOR" "$T_A" "$T_B" "$T_C" "$T_A")" reuse_run
all_built "a changed worlds list in the mines config builds every zone, and names it alone" "riftal-game mines-worlds differs between $G_DONOR and $GAME"
std_donor
IT="$I_DONOR designer-shared=$T_A zone-lumber=$T_A zone-pit=$T_B" reuse_run
all_built "a changed shared key builds every zone" "riftal-infra designer-shared differs between $I_DONOR and $I_BUILT"
std_donor
IT="$I_DONOR designer-shared=$T_C zone-lumber=$T_B zone-pit=$T_B" reuse_run
expect "a changed zone key builds that zone alone" 0 "zone lumber: built, its recipe, specs, data or checks differ between riftal-infra $I_DONOR and $I_BUILT"
has "zone pit: copied from $DONOR" && logged "^build lumber" && ! logged "^build pit " && pass "the zone whose key is the same is copied" || fail "the other zone was not copied: $(cat "$TMP/out")"
std_donor
IT="$I_DONOR designer-shared=$T_C zone-lumber=$T_A zone-pit=$T_C" reuse_run
expect "a changed key of the other zone builds that zone alone" 0 "zone pit: built, its recipe, specs, data or checks differ between riftal-infra"
has "zone lumber: copied from $DONOR" && logged "^build pit " && ! logged "^build lumber" && pass "the zone whose key is the same is copied, whichever it is" || fail "lumber was not copied: $(cat "$TMP/out")"
std_donor
IT="$I_DONOR designer-shared=$T_C zone-lumber=$T_A" reuse_run
expect "a zone with no key at the image's commit is built" 0 "zone pit: built, its inputs could not be read at riftal-infra $I_DONOR or $I_BUILT"
has "zone lumber: copied from $DONOR" && pass "a zone that has a key is still copied" || fail "lumber was not copied: $(cat "$TMP/out")"
std_donor
IN="$I_BUILT designer-shared=$T_C zone-lumber=$T_A" reuse_run
expect "a zone with no key at the commit being built is built" 0 "zone pit: built, its inputs could not be read at riftal-infra"
std_donor
sed -i "s/^org.riftal.infra-commit=.*/org.riftal.infra-commit=$I_BUILT/" "$(img_dir "$DONOR")/labels"
IT="" reuse_run
expect "an image of the riftal-infra commit being built needs no second read of its keys" 0 "zone pit: copied from $DONOR"
std_donor
sed -i "s/lumber=$OLD:/lumber=$NEW:/" "$(img_dir "$DONOR")/labels"
IT="$I_DONOR designer-shared=$T_C zone-lumber=$T_A zone-pit=$T_A" reuse_run
expect "a lock that does not match the image's level builds that zone though its key is the same" 0 "zone lumber: built, its lock holds content_sha256 $OLD and $DONOR holds $NEW"
has "zone pit: built, its recipe, specs, data or checks differ" && pass "the other zone is judged on its key" || fail "unexpected reasons: $(cat "$TMP/out")"
std_donor
GT="" reuse_run
all_built "unread trees of the image's riftal-game commit build every zone" "the trees of riftal-game $G_DONOR, the release image's, could not be read"
std_donor
GN="" reuse_run
all_built "unread trees of the commit being built build every zone" "the trees of riftal-game $GAME could not be read"
std_donor
IN="" reuse_run
all_built "unread riftal-infra trees build every zone" "the trees of riftal-infra could not be read"
std_donor
GT="$(fp "$GAME" "$T_A" "$T_B")" reuse_run
all_built "trees read at another commit than the image's are not taken for its own" "the trees of riftal-game $G_DONOR, the release image's, could not be read"
std_donor
sed -i "s/^org.riftal.game-commit=.*/org.riftal.game-commit=$GAME/" "$(img_dir "$DONOR")/labels"
GT="" reuse_run
expect "an image of the commit being built needs no second read of its trees" 0 "zone pit: copied from $DONOR"

std_donor
rm "$TMP/img/list"
reuse_run
all_built "no earlier image builds every zone" "this daemon holds no release image"
std_donor
: > "$(img_dir "$DONOR")/labels"
reuse_run
all_built "an image without the labels builds every zone" "$DONOR lacks a full org.riftal.game-commit and infra-commit, a core-image or a levels label"
std_donor
sed -i "s/^org.riftal.infra-commit=.*/org.riftal.infra-commit=abc123/" "$(img_dir "$DONOR")/labels"
reuse_run
all_built "an image whose commit label is not a full sha builds every zone" "$DONOR lacks a full"
std_donor
sed -i 's/^org.riftal.levels=.*/org.riftal.levels=lumber=zz,pit=nothing/' "$(img_dir "$DONOR")/labels"
reuse_run
all_built "a levels label that holds no pair of digests builds every zone" "$DONOR records no level for it"

std_donor
std_image riftal/pocketmine-mp:older 2026-12-14T20:00:00Z '["sha256:aa","sha256:bb","sha256:cc"]'
printf '%s\nriftal/pocketmine-mp:older\n' "$DONOR" > "$TMP/img/list"
sed -i "s|^org.riftal.core-image=.*|org.riftal.core-image=local-pocketmine-mp:$OTHER_PIN|" "$(img_dir "$DONOR")/labels"
reuse_run
all_built "only the newest release image is considered" "$DONOR was built on core image"
printf '2026-12-16T20:00:00Z\n' > "$(img_dir riftal/pocketmine-mp:older)/created"
reuse_run
expect "the newest image is told by its created time, not by its place in the list" 0 "zone pit: copied from riftal/pocketmine-mp:older"

std_donor
STUB_COPY_FAIL=1 reuse_run
all_built "a level that cannot be read out of the image is built" "its level could not be copied out of $DONOR"

std_donor
printf 'added after the manifest\n' > "$TMP/donorfs/pit/db/added"
reuse_run
expect "a copied level whose files do not hash to its manifest fails the run" 1 "zone pit: the files of the level in $DONOR do not hash to the ${TREE[pit]} its manifest names"
has "levels set to rebuild" && ! logged "^release " && ! logged "^build" && pass "no image is built and no level is rebuilt after it" || fail "the run went on after a failed copy"
[ ! -e "$TMP/vols/riftal_smoke_level_pit" ] && pass "the failed folder never reached its build volume" || fail "the build volume was written from a failed copy"
std_donor
sed -i "s/pit=$OLD:${TREE[pit]}/pit=$OLD:$NEW/" "$(img_dir "$DONOR")/labels"
reuse_run
expect "a copied level whose manifest tree hash is not the image's label's fails the run" 1 "zone pit: the manifest in $DONOR holds tree_sha256 ${TREE[pit]} and the levels label of the image holds $NEW"
std_donor
printf '{\n  "content_sha256": "%s",\n  "tree_sha256": "%s"\n}\n' "$NEW" "${TREE[pit]}" > "$TMP/donorfs/pit/level-manifest.json"
reuse_run
expect "a copied level whose manifest is not the lock's fails the run" 1 "zone pit: the manifest in $DONOR holds content_sha256 $NEW and the lock holds $OLD"
std_donor
rm "$TMP/donorfs/pit/level-manifest.json"
reuse_run
expect "a copied level with no manifest fails the run" 1 "zone pit: the level in $DONOR holds no level-manifest.json"
std_donor
ln -s level.dat "$TMP/donorfs/pit/link" 2>/dev/null || cp "$TMP/donorfs/pit/level.dat" "$TMP/donorfs/pit/link"
if [ -L "$TMP/donorfs/pit/link" ]; then
  reuse_run
  expect "a copied level holding a link fails the run" 1 "zone pit: link in $DONOR is neither a regular file nor a directory"
fi

std_donor
LEVELS_MODE=rebuild reuse_run
all_built "levels set to rebuild builds every zone" "levels is rebuild"
std_donor
LEVELS_MODE=sideways reuse_run
expect "an unknown levels value is refused" 1 'levels "sideways" is neither reuse nor rebuild'
logged "^build" && fail "a level was built under an unknown levels value" || pass "nothing is built under an unknown levels value"
std_donor
BUILT="$NEW" REUSE_GAME_NOW="$GN" REUSE_GAME_THEN="$GT" REUSE_INFRA_NOW="$IN" REUSE_INFRA_THEN="$IT" run_venue x relock "$PIN" "$ID"
expect "a relock never copies a level" 0 "zone pit: built, a relock never copies a level"
has "zone lumber: built, a relock never copies a level" && logged "^build lumber" && ! has "copied from" && pass "every zone is built in a relock, whatever the image holds" || fail "a relock copied a level"

std_donor
out="$(PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_IMG="$TMP/img" bash "$SCRIPT" donor "$PIN")"
[ "$out" = "$(printf 'tag=%s\ngame=%s\ninfra=%s' "$DONOR" "$G_DONOR" "$I_DONOR")" ] && pass "donor names the newest release image and the two commits it was built from" || fail "donor printed: $out"
rm "$TMP/img/list"
out="$(PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_IMG="$TMP/img" bash "$SCRIPT" donor "$PIN")"
[ -z "$out" ] && pass "donor prints nothing when no release image is on the daemon" || fail "donor printed: $out"
std_donor
: > "$(img_dir "$DONOR")/labels"
out="$(PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_IMG="$TMP/img" bash "$SCRIPT" donor "$PIN")"
[ -z "$out" ] && pass "donor prints nothing for an image without the commit labels" || fail "donor printed: $out"
bash "$SCRIPT" donor 'main' >/dev/null 2>&1 && fail "donor took a pin that is not a sha" || pass "donor refuses a pin that is not a sha"

# The trees read from git: a commit that changed only something else keeps the
# compared trees, a change to one compared path changes it alone, and a shallow
# checkout cannot read any commit but its own.
repo="$TMP/gitrepo"
mkdir -p "$repo/designbridge" "$repo/lib/src/RiftalGames/Lib/Block" "$repo/other" "$repo/designer" "$repo/mines/resources/worlds"
git -C "$repo" init -q
printf 'a\n' > "$repo/designbridge/x"
printf 'a\n' > "$repo/lib/src/RiftalGames/Lib/Block/AtRest.php"
printf 'a\n' > "$repo/other/y"
printf 'a\n' > "$repo/designer/z"
printf 'worlds:\n  lumber: "worlds/lumber.json"\n\n# a comment\ndefault_reset_percent: 60\n' > "$repo/mines/resources/config.yml"
printf '{}\n' > "$repo/mines/resources/worlds/lumber.json"
gitc() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.autocrlf=false "$@"; }
gitc add -A
gitc commit -q -m one
C1="$(git -C "$repo" rev-parse HEAD)"
printf 'b\n' > "$repo/other/y"
gitc commit -q -a -m two
C2="$(git -C "$repo" rev-parse HEAD)"
printf 'b\n' > "$repo/designbridge/x"
gitc commit -q -a -m three
C3="$(git -C "$repo" rev-parse HEAD)"
printf 'b\n' > "$repo/designer/z"
gitc commit -q -a -m four
C4="$(git -C "$repo" rev-parse HEAD)"
trees() { bash "$SCRIPT" trees "$1" "$repo" "$2"; }
tail_of() { printf '%s' "${1#* }"; }
t1="$(trees game "$C1")"
[ "${t1%% *}" = "$C1" ] && [[ "$(tail_of "$t1")" =~ ^designbridge=[0-9a-f]{40}\ lib/src/RiftalGames/Lib/Block=[0-9a-f]{40}\ mines/resources/worlds=[0-9a-f]{40}\ mines-worlds=[0-9a-f]{64}$ ]] \
  && pass "trees game prints the commit, the trees of designbridge, lib's Block folder and the mine fragments, and the digest of the worlds list" || fail "trees game printed: $t1"
[ "$(tail_of "$t1")" = "$(tail_of "$(trees game "$C2")")" ] && pass "a commit that changed neither path leaves the trees equal" || fail "an unrelated commit changed the trees"
[ "$(tail_of "$t1")" != "$(tail_of "$(trees game "$C3")")" ] && pass "a commit that changed designbridge changes the trees" || fail "a designbridge change left the trees equal"
t3="$(trees game "$C3")"
git clone -q --depth 1 "file://$(cd "$repo" && pwd)" "$TMP/shallow" 2>/dev/null
[ -n "$(bash "$SCRIPT" trees game "$TMP/shallow" HEAD 2>/dev/null)" ] && pass "a shallow checkout reads its own commit" || fail "a shallow checkout could not read its own commit"
bash "$SCRIPT" trees game "$TMP/shallow" "$C1" >/dev/null 2>&1 && fail "a shallow checkout read an older commit" || pass "a shallow checkout cannot read an older commit, so the zones would be built"
printf 'worlds:\n  lumber: "worlds/lumber.json"\n\n# another comment\ndefault_reset_percent: 75\nprices: 1\n' > "$repo/mines/resources/config.yml"
gitc commit -q -a -m prices
C5="$(git -C "$repo" rev-parse HEAD)"
[ "$(tail_of "$(trees game "$C4")")" = "$(tail_of "$(trees game "$C5")")" ] && pass "a mines config change outside the worlds list leaves the fingerprint equal" || fail "a prices change moved the fingerprint"
printf 'worlds:\n  lumber: "worlds/lumber.json"\n  quarry: "worlds/quarry.json"\n' > "$repo/mines/resources/config.yml"
gitc commit -q -a -m world
t6="$(trees game HEAD)"
[ "$(tail_of "$(trees game "$C5")")" != "$(tail_of "$t6")" ] && pass "an added world in the mines config changes the fingerprint" || fail "an added world left the fingerprint equal"
printf '{"ores":1}\n' > "$repo/mines/resources/worlds/lumber.json"
gitc commit -q -a -m fragment
[ "$(tail_of "$t6")" != "$(tail_of "$(trees game "$(git -C "$repo" rev-parse HEAD)")")" ] && pass "a changed fragment changes the fingerprint" || fail "a changed fragment left the fingerprint equal"
git -C "$repo" rm -q mines/resources/config.yml
gitc commit -q -m noconfig
bash "$SCRIPT" trees game "$repo" HEAD >/dev/null 2>&1 && fail "a commit without the mines config was read" || pass "a commit without the mines config worlds list is unreadable"
git -C "$repo" rm -q -r designer
gitc commit -q -m five
bash "$SCRIPT" trees infra "$repo" HEAD >/dev/null 2>&1 && fail "a commit without designer/ was read" || pass "a commit without a compared path is unreadable"
bash "$SCRIPT" trees both "$repo" HEAD >/dev/null 2>&1 && fail "trees took an unknown repository name" || pass "trees refuses an unknown repository name"

# The riftal-infra keys read from git. Two zones: alpha, whose steps are a spec
# of its own and one both zones name, and beta, which also builds a structure
# from a source folder. A change is judged by which of designer-shared and the
# zone keys it moves.
irepo="$TMP/infrarepo"
mkdir -p "$irepo/designer/levels" "$irepo/designer/specs" "$irepo/designer/sources/beta_src" "$irepo/designer/designer" "$irepo/designer/tests" "$irepo/designer/reports"
git -C "$irepo" init -q
igit() { git -C "$irepo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.autocrlf=false "$@"; }
iput() { mkdir -p "$(dirname "$irepo/$1")"; printf '%s\n' "$2" > "$irepo/$1"; }
iput designer/levels/alpha.json '{"steps":[{"build":"fill_box","spec":"specs/alpha.json"},{"build":"fill_box","spec":"specs/both.json"}]}'
iput designer/levels/beta.json '{"steps":[{"build":"structure","spec":"specs/beta_structure.json"},{"build":"fill_box","spec":"specs/beta.json"},{"build":"fill_box","spec":"specs/both.json"}]}'
iput designer/levels/alpha.lock.json '{"content_sha256":"1"}'
iput designer/levels/beta.lock.json '{"content_sha256":"2"}'
iput designer/levels/README.md 'recipes'
iput designer/specs/alpha.json '{"world":"alpha","n":1}'
iput designer/specs/beta.json '{"world":"beta","n":1}'
iput designer/specs/both.json '{"world":"alpha","n":1}'
iput designer/specs/beta_structure.json '{"world":"beta","source":"sources/beta_src","file":"b.bin"}'
iput designer/specs/unnamed.json '{"n":1}'
iput designer/sources/beta_src/pins.json '{"pin":1}'
iput designer/sources/beta_src/data.bin 'cells 1'
iput designer/designer/code.py 'print(1)'
iput designer/tests/t.py 'assert 1'
iput designer/DECISIONS.md 'notes 1'
iput designer/reports/.gitkeep ''
printf 'version: 1\ndefaults:\n  max_seconds: 10\nchecks:\n  - check: warp_safe\n    zone: alpha\n    at: a\n  - check: warp_safe\n    zone: beta\n    at: b\n  - check: no_holes\n    world: alpha\n' > "$irepo/designer/checks.yaml"
cat > "$irepo/designer/world_index.json" <<'JSON'
{"default_world": "design", "locations": [{"name": "a", "pos": [0, 0, 0], "world": "alpha"}, {"name": "b", "pos": [0, 0, 0], "world": "beta"}, {"name": "d", "pos": [0, 0, 0], "world": "design"}], "regions": [], "updated": "1", "version": 1, "worlds": [{"name": "alpha"}, {"name": "beta"}, {"name": "design"}]}
JSON
# Commits what is staged under a message and prints the new commit.
icommit() { igit add -A; igit commit -q -m "$1"; git -C "$irepo" rev-parse HEAD; }
declare -A IFPC
ifp() {
  if [ -z "${IFPC[$1]:-}" ]; then IFPC[$1]="$(bash "$SCRIPT" trees infra "$irepo" "$1")"; fi
  printf '%s' "${IFPC[$1]}"
}
# $1 a line of keys, $2 a name. Prints the key of that name.
ikey() {
  local entry
  for entry in ${1#* }; do
    if [ "${entry%%=*}" = "$2" ]; then printf '%s' "${entry#*=}"; fi
  done
}
# $1 a case, $2 the commit before, $3 the commit after, then the keys that must
# differ between them, in the order designer-shared, zone-alpha, zone-beta.
imoves() {
  local name="$1" before after key got="" want
  before="$(ifp "$2")"
  after="$(ifp "$3")"
  shift 3
  for key in designer-shared zone-alpha zone-beta; do
    if [ -z "$(ikey "$before" "$key")" ] || [ "$(ikey "$before" "$key")" != "$(ikey "$after" "$key")" ]; then got+="$key "; fi
  done
  want="$*"
  want="${want:+$want }"
  [ "$got" = "$want" ] && pass "$name" || fail "$name: moved '${got}', wanted '${want}'"
}
# $1 a case, then the arguments of icommit. A commit that cannot be read.
iunreadable() {
  local name="$1" commit
  commit="$(icommit "$name")"
  bash "$SCRIPT" trees infra "$irepo" "$commit" >/dev/null 2>&1 && fail "$name was read" || pass "$name is unreadable, so every zone is built"
}

P0="$(icommit base)"
[[ "$(ifp "$P0")" =~ ^$P0\ designer-shared=[0-9a-f]{40}\ zone-alpha=[0-9a-f]{40}\ zone-beta=[0-9a-f]{40}$ ]] \
  && pass "trees infra prints the commit, the shared key and one key per recipe" || fail "trees infra printed: $(ifp "$P0")"

iput designer/levels/alpha.json '{"steps":[{"build":"fill_box","spec":"specs/alpha.json"},{"build":"fill_box","spec":"specs/both.json"}],"seed":2}'
P1="$(icommit recipe-alpha)"
imoves "a changed recipe moves its zone's key alone" "$P0" "$P1" zone-alpha
iput designer/specs/beta.json '{"world":"beta","n":2}'
P2="$(icommit spec-beta)"
imoves "a changed spec of one zone moves that zone's key alone" "$P1" "$P2" zone-beta
iput designer/specs/both.json '{"world":"alpha","n":2}'
P3="$(icommit spec-both)"
imoves "a spec two recipes name moves both zones' keys and not the shared one" "$P2" "$P3" zone-alpha zone-beta
iput designer/sources/beta_src/data.bin 'cells 2'
P4="$(icommit source-file)"
imoves "a file in a folder a spec names as its source moves that zone's key alone" "$P3" "$P4" zone-beta
iput designer/sources/beta_src/extra.json '{"x":1}'
P5="$(icommit source-new)"
imoves "a file added to that folder moves that zone's key alone" "$P4" "$P5" zone-beta
printf 'version: 1\ndefaults:\n  max_seconds: 10\nchecks:\n  - check: warp_safe\n    zone: alpha\n    at: a2\n  - check: warp_safe\n    zone: beta\n    at: b\n  - check: no_holes\n    world: alpha\n' > "$irepo/designer/checks.yaml"
P6="$(icommit check-alpha)"
imoves "a changed check carrying a zone moves that zone's key alone" "$P5" "$P6" zone-alpha
printf 'version: 1\ndefaults:\n  max_seconds: 10\nchecks:\n  - check: warp_safe\n    zone: alpha\n    at: a2\n  - check: warp_safe\n    zone: beta\n    at: b\n  - check: no_holes\n    world: beta\n' > "$irepo/designer/checks.yaml"
P7="$(icommit check-unzoned)"
imoves "a changed check with no zone moves the shared key" "$P6" "$P7" designer-shared
printf 'version: 1\ndefaults:\n  max_seconds: 20\nchecks:\n  - check: warp_safe\n    zone: alpha\n    at: a2\n  - check: warp_safe\n    zone: beta\n    at: b\n  - check: no_holes\n    world: beta\n' > "$irepo/designer/checks.yaml"
P8="$(icommit check-defaults)"
imoves "changed check defaults move the shared key" "$P7" "$P8" designer-shared
sed -i 's/"name": "a", "pos": \[0, 0, 0\]/"name": "a", "pos": [1, 0, 0]/' "$irepo/designer/world_index.json"
P9="$(icommit index-alpha)"
imoves "a changed index entry of a zone's world moves that zone's key alone" "$P8" "$P9" zone-alpha
sed -i 's/"name": "d", "pos": \[0, 0, 0\]/"name": "d", "pos": [1, 0, 0]/' "$irepo/designer/world_index.json"
P10="$(icommit index-design)"
imoves "a changed index entry of a world no recipe builds moves the shared key" "$P9" "$P10" designer-shared
sed -i 's/"updated": "1"/"updated": "2"/' "$irepo/designer/world_index.json"
P11="$(icommit index-stamp)"
imoves "the index's updated stamp moves no key" "$P10" "$P11"
iput designer/designer/code.py 'print(2)'
P12="$(icommit code)"
imoves "a changed file of the toolkit moves the shared key" "$P11" "$P12" designer-shared
iput designer/specs/unnamed.json '{"n":2}'
P13="$(icommit unnamed-spec)"
imoves "a spec no recipe names moves the shared key" "$P12" "$P13" designer-shared
iput designer/tests/t.py 'assert 2'
iput designer/DECISIONS.md 'notes 2'
iput designer/levels/README.md 'recipes 2'
iput designer/levels/alpha.lock.json '{"content_sha256":"3"}'
iput designer/reports/r.png 'png'
P14="$(icommit inert)"
imoves "tests, markdown, a lock and the reports folder move no key" "$P13" "$P14"
iput designer/levels/gamma.json '{"steps":[{"build":"fill_box","spec":"specs/gamma.json"}]}'
iput designer/specs/gamma.json '{"world":"gamma"}'
P15="$(icommit new-zone)"
imoves "a new zone moves no other key" "$P14" "$P15"
[ -n "$(ikey "$(ifp "$P15")" zone-gamma)" ] && pass "the new zone has a key of its own" || fail "the new zone has no key"
git -C "$irepo" rm -q designer/levels/gamma.json designer/specs/gamma.json
igit commit -q -m drop-zone

iput designer/levels/alpha.json '{"steps":[{"build":"fill_box","spec":"specs/missing.json"}]}'
iunreadable "a recipe naming a spec that is not committed"
iput designer/levels/alpha.json '{"steps":[{"build":"fill_box","spec":"../specs/alpha.json"}]}'
iunreadable "a recipe naming a spec outside designer/"
iput designer/levels/alpha.json '{"steps":[]}'
iunreadable "a recipe with no steps"
iput designer/levels/alpha.json '{"steps":[{"build":"fill_box","spec":"specs/alpha.json"}]}'
iput designer/specs/beta_structure.json '{"world":"beta","source":"."}'
iunreadable "a spec whose source is the whole of designer/"
iput designer/specs/beta_structure.json '{"world":"beta","source":"specs"}'
iunreadable "a spec whose source is the folder of the specs"
iput designer/specs/beta_structure.json '{"world":"beta","source":"sources/none"}'
iunreadable "a spec whose source folder holds nothing"
iput designer/specs/beta_structure.json '{"world":"beta","source":"sources/beta_src"}'
git -C "$irepo" rm -q designer/world_index.json
iunreadable "a commit with no index"

STATUS=0
bash "$SCRIPT" resolve-commit "$WORKFLOW" relock "$NAMED" > "$TMP/out" 2> "$TMP/err" || STATUS=$?
[ "$STATUS" -eq 1 ] && [ ! -s "$TMP/out" ] && grep -q 'game_commit names the commit of a release' "$TMP/err" && pass "a refused game_commit leaves its reason on stderr, where a command substitution does not take it" || fail "resolve-commit wrote its refusal to stdout"
bash "$SCRIPT" resolve-commit "$WORKFLOW" release 'main' > "$TMP/out" 2> "$TMP/err" || true
[ ! -s "$TMP/out" ] && grep -q 'is not a full 40-character lowercase' "$TMP/err" && pass "a malformed game_commit is refused on stderr" || fail "a malformed game_commit was reported on stdout"
bash "$SCRIPT" resolve-commit "$TMP/unpinned.yml" release "" > "$TMP/out" 2> "$TMP/err" || true
[ ! -s "$TMP/out" ] && grep -q 'no riftal-game commit is pinned' "$TMP/err" && pass "a workflow with no pin is refused on stderr" || fail "the missing pin was reported on stdout"

grep -q 'levels:' "$WORKFLOW" && sed -n '/^      levels:/,/^      runner_label:/p' "$WORKFLOW" | grep -q 'options: \[reuse, rebuild\]' \
  && sed -n '/^      levels:/,/^      runner_label:/p' "$WORKFLOW" | grep -q 'default: reuse' && pass "the levels input is reuse or rebuild and defaults to reuse" || fail "the levels input is not reuse or rebuild with a default of reuse"
grep -q 'LEVELS_MODE: \${{ inputs.levels }}' "$WORKFLOW" && pass "the script gets levels as an environment value" || fail "levels does not reach the script"
donor_line="$(grep -n 'name: The release image the levels can be copied from' "$WORKFLOW" | cut -d: -f1)"
trees_line="$(grep -n 'name: What builds a level, now and at the last release image' "$WORKFLOW" | cut -d: -f1)"
[ -n "$donor_line" ] && [ -n "$trees_line" ] && [ "$donor_line" -lt "$trees_line" ] && [ "$trees_line" -lt "$(grep -n 'name: Rebuild the levels' "$WORKFLOW" | cut -d: -f1)" ] \
  && grep -q "if: inputs.mode == 'release' && inputs.levels != 'rebuild'" "$WORKFLOW" && pass "the image and the trees are read before the levels, and only for a release that does not rebuild" || fail "the donor steps are missing, late or not limited to a release"
grep -q 'bash deploy/level-venue.sh donor "\$CORE_PIN"' "$WORKFLOW" && grep -q 'git fetch --quiet --no-tags --depth=1 origin "\$DONOR_INFRA"' "$WORKFLOW" && grep -q '\[\[ "\$DONOR_INFRA" =~ \^\[0-9a-f\]{40}\$ \]\]' "$WORKFLOW" \
  && pass "the donor's riftal-infra commit is fetched only when it is a full sha, from an environment value" || fail "the fetch of the donor's riftal-infra commit is not guarded"
sed -n '/name: riftal-game source of the last release image/,/persist-credentials/p' "$WORKFLOW" | grep -q 'continue-on-error: true' \
  && grep -q '/.game-donor/' "$WORKFLOW" && pass "a donor checkout that fails does not fail the run, and its folder is excluded from git status" || fail "the donor checkout can fail the run"

grep -q 'ref: \${{ steps.commit.outputs.commit }}' "$WORKFLOW" && grep -q "if: inputs.game_commit != ''" "$WORKFLOW" && grep -q "if: inputs.game_commit == ''" "$WORKFLOW" && pass "the checkout is the resolved commit when game_commit is set, the pin when it is not" || fail "the game checkout is not tied to game_commit"
grep -q 'BUILT: \${{ steps.commit.outputs.commit }}' "$WORKFLOW" && grep -q 'commit="\$BUILT"' "$WORKFLOW" && ! grep -q 'deploy/level-venue.sh game-commit' "$WORKFLOW" && pass "GAME_COMMIT, which the locks and the release image carry, is the resolved commit, never re-read from the pin" || fail "the staged commit is not the resolved one"
grep -q 'bash deploy/level-venue.sh check-snapshot .game-src' "$WORKFLOW" && grep -q 'bash deploy/level-venue.sh check-head "\$BUILT" "\$head"' "$WORKFLOW" && pass "a named commit is checked against main's head and the snapshot" || fail "the checks of a named commit are not in the workflow"
feedback_line="$(grep -n 'name: Feedback worker tests at game_commit' "$WORKFLOW" | cut -d: -f1)"
[ -n "$feedback_line" ] && grep -q 'bash images/feedback-worker/selftest.sh .game-src .game-src' "$WORKFLOW" \
  && [ "$feedback_line" -lt "$(grep -n 'name: Build every plugin' "$WORKFLOW" | cut -d: -f1)" ] \
  && [ "$feedback_line" -lt "$(grep -n 'name: Rebuild the levels' "$WORKFLOW" | cut -d: -f1)" ] \
  && pass "the feedback worker tests run against the named commit before any image is built" || fail "the feedback worker tests are missing or too late"
# An input is used as text in a shell line only through an environment value.
loose="$(grep '\${{' "$WORKFLOW" | grep -v -E '^\s+(([A-Z_]+|ref|ssh-key|runs-on|group): )' || true)"
[ -z "$loose" ] && pass "every \${{ }} expression is an environment value, a with: value or the runs-on" || fail "a \${{ }} expression sits where a shell line could read it: $loose"

grep -q 'GAME_MAIN_COMMIT: \${{ inputs.game_main_commit }}' "$WORKFLOW" && grep -q 'MAIN_HEAD: \${{ inputs.game_main_commit }}' "$WORKFLOW" && pass "the workflow passes the dispatcher's main head to the script and to the early check" || fail "the workflow does not pass game_main_commit"

if sed 's/--network none//g' "$WORKFLOW" "$SCRIPT" | grep -q 'privileged\|--device\|cap-add\|network: host\|--network\|pid: host\|--pid\|ports:\|upload-artifact\|docker login\|docker push'; then
  fail "the workflow or script names a flag the sidecar rule forbids"
else
  pass "no forbidden flag, upload or registry in the workflow or script"
fi
[ "$(sed -n '/^jobs:/,$p' "$WORKFLOW" | grep -c '^    runs-on:')" -eq 2 ] && pass "the workflow is two jobs, venue and push" || fail "the workflow is not two jobs"
CODE="$(grep -v '^ *#' "$WORKFLOW")"
VENUE_JOB="$(sed -n '/^  venue:/,/^  push:/p' <<<"$CODE")"
PUSH_JOB="$(sed -n '/^  push:/,$p' <<<"$CODE")"
[ "$(grep -c 'packages: write' <<<"$CODE")" -eq 1 ] && grep -q 'packages: write' <<<"$PUSH_JOB" && ! grep -q 'packages:' <<<"$VENUE_JOB" \
  && [ "$(sed -n '1,/^jobs:/p' <<<"$CODE" | grep -c 'packages:')" -eq 0 ] && pass "packages: write is on the push job alone" || fail "packages: write is not on the push job alone"
grep -q '^    needs: venue$' <<<"$PUSH_JOB" && grep -q '^    continue-on-error: true$' <<<"$PUSH_JOB" && ! grep -q '^    continue-on-error' <<<"$VENUE_JOB" \
  && pass "the push job follows a passed venue and a failed push never fails the run" || fail "the push job is not a continue-on-error job after venue"
grep -q "if: inputs.mode == 'release' && vars.RIFTAL_REGISTRY_PUSH == 'on'" <<<"$PUSH_JOB" && pass "the push waits for a release and for the owner's variable" || fail "the push is not gated on a release and RIFTAL_REGISTRY_PUSH"
[ "$(grep -c 'github.token' <<<"$CODE")" -eq 1 ] && grep -q 'GITHUB_TOKEN: \${{ github.token }}' <<<"$PUSH_JOB" && pass "the token is read once, into the push step's environment" || fail "the token is read somewhere else than the push step"
grep -q 'bash deploy/registry-push.sh push "\$RELEASE_REF" "\$RELEASE_ID" "\$OPS_REF" "\$OPS_ID"' <<<"$PUSH_JOB" \
  && grep -q 'bash deploy/registry-push.sh refs "\$REFS_FILE"' <<<"$VENUE_JOB" && pass "the push sends the images and ids the venue job named" || fail "the push and the venue job do not agree on the images"
! grep -q 'docker login\|docker push\|upload-artifact\|persist-credentials: true' "$WORKFLOW" && pass "the workflow itself never logs in, pushes or uploads an artifact" || fail "the workflow logs in, pushes or uploads"
refs_line="$(grep -n 'name: Name the images a push would send' "$WORKFLOW" | cut -d: -f1)"
rehearse_line="$(grep -n 'name: Rehearse GO-LIVE' "$WORKFLOW" | cut -d: -f1)"
[ -n "$refs_line" ] && [ "$refs_line" -gt "$rehearse_line" ] && pass "images are named only after the rehearsal that must pass" || fail "the images are named before the rehearsal"

if [ "$FAILURES" -ne 0 ]; then
  printf '%s check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all checks passed\n'

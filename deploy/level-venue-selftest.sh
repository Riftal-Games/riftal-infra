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

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$1 $2" in
  "image inspect")
    if [[ "${*: -1}" == "local-pocketmine-mp:$STUB_PIN" ]]; then printf '%s\n' "$STUB_ID"; exit 0; fi
    if [[ "${*: -1}" == riftal*/pocketmine-mp:* ]]; then printf 'org.riftal.game-commit=x\n'; exit 0; fi
    exit 1 ;;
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
  PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_PIN="$PIN" STUB_ID="$ID" STUB_BUILT_SHA="${BUILT:-$NEW}" \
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
grep -q -- '--privileged\|--device\|--cap-add\|--network\|--pid\| -p ' "$TMP/log" && fail "a forbidden docker flag was used" || pass "no privileged, device, capability, network, pid or publish flag"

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

grep -q 'runs-on: \${{ fromJSON(format(.\["self-hosted","linux","{0}"\]., inputs.runner_label || .riftal.)) }}' "$WORKFLOW" && pass "the job runs on the riftal runners unless a runner_label is given" || fail "runs-on does not fall back to the riftal runners"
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

if grep -q 'privileged\|--device\|cap-add\|network: host\|--network\|pid: host\|--pid\|ports:\|upload-artifact\|docker login\|docker push' "$WORKFLOW" "$SCRIPT"; then
  fail "the workflow or script names a flag the sidecar rule forbids"
else
  pass "no forbidden flag, upload or registry in the workflow or script"
fi
grep -q 'group: level-venue' "$WORKFLOW" && pass "one concurrency group" || fail "workflow shape"
[ "$(sed -n '/^jobs:/,$p' "$WORKFLOW" | grep -c '^    runs-on:')" -eq 1 ] && pass "everything is one job" || fail "the workflow has more than one job"

if [ "$FAILURES" -ne 0 ]; then
  printf '%s check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all checks passed\n'

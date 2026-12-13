#!/usr/bin/env bash
# Self-test that RiftalDifficulty runs every level on normal difficulty, whatever
# the level stores (riftal-infra#1732).
#
# One container of the pinned core image boots the real core five times over one
# data folder. SeedProbe makes the folder: the default level stores peaceful and
# a second level stores hard. Then each boot starts from its own copy of it, with
# ReadProbe reading World::getDifficulty() after the plugin has run, which is the
# value hunger, healing and the join packet use:
#   shipped      RiftalDifficulty as shipped: both levels read normal.
#   control      no plugin: the levels read the values they store, and
#                server.properties says normal, so it alone pins nothing.
#   no-listener  a copy that pins only the levels loaded at enable: the level
#                loaded later reads hard.
#   no-sweep     a copy that pins only a level loaded later: the level loaded at
#                boot reads peaceful.
# Core stores a difficulty in level.dat and nothing else in this boot sets one,
# so a control that reads the stored values shows the reading can fail.
#
# Runs the pinned core image from ../../core-image.sha, present only on the
# self-hosted runners' Docker daemon. It publishes no port and keeps nothing:
# the data folders are the container's own, removed with it.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$DIR/../RiftalDifficulty.php"
. "$DIR/../../core-image.sh"
core_image || { printf 'the difficulty pin was never checked\n'; exit 1; }
IMAGE="$CORE_IMAGE"
ERRORS='CRITICAL|EMERGENCY|Exception|Stack trace|Fatal error'

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=15
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stack="$work/stack"
mkdir "$stack"
cp "$PLUGIN" "$DIR/SeedProbe.php" "$DIR/ReadProbe.php" "$stack/"

# $1 the control's name, $2 the text of the plugin to replace, $3 what replaces it
mutant() {
  grep -qF "$2" "$PLUGIN" \
    || { printf '::error::RiftalDifficulty.php no longer holds the text the %s control replaces\n' "$1"; exit 1; }
  while IFS= read -r line; do
    printf '%s\n' "${line//"$2"/"$3"}"
  done <"$PLUGIN" >"$stack/$1.php"
  if cmp -s "$stack/$1.php" "$PLUGIN"; then
    printf '::error::the %s control did not change RiftalDifficulty.php\n' "$1"
    exit 1
  fi
}
mutant no-listener '$this->pin($event->getWorld());' ''
mutant no-sweep '$this->pin($world);' ''

cat >"$stack/boot-all.sh" <<'BOOT'
#!/usr/bin/env bash
set -uo pipefail
cd /opt/pocketmine
EXTRA=()

# $1 the boot's name, $2 its data folder, then source:target pairs naming the
# plugins to load from /boot-plugins. EXTRA holds any further core flags.
boot() {
  local name="$1" data="$2" roster="/tmp/roster-$1" status=0 pair
  shift 2
  mkdir "$roster"
  for pair in "$@"; do
    cp "/boot-plugins/${pair%%:*}" "$roster/${pair#*:}"
  done
  printf '== boot %s\n' "$name"
  DIFFICULTY_SELFTEST_VARIANT="$name" timeout 120 php PocketMine-MP.phar --no-wizard \
    "--data=$data" "--plugins=$roster" --level-name=alpha --level-type=flat \
    --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 \
    "${EXTRA[@]}" 2>&1 || status=$?
  printf 'selftest-exit %s %s\n' "$name" "$status"
}

EXTRA=(--difficulty=0)
boot seed /tmp/seed SeedProbe.php:SeedProbe.php
EXTRA=()
for name in shipped control no-listener no-sweep; do
  cp -r /tmp/seed "/tmp/data-$name"
done
boot shipped /tmp/data-shipped RiftalDifficulty.php:RiftalDifficulty.php ReadProbe.php:ReadProbe.php
boot control /tmp/data-control ReadProbe.php:ReadProbe.php
boot no-listener /tmp/data-no-listener no-listener.php:RiftalDifficulty.php ReadProbe.php:ReadProbe.php
boot no-sweep /tmp/data-no-sweep no-sweep.php:RiftalDifficulty.php ReadProbe.php:ReadProbe.php
BOOT
chmod -R a+rX "$stack"

container="riftal_selftest_difficulty_$$_$RANDOM"
status=0
timeout 600 docker run --rm --pull never --name "$container" -m 2g --cpus 2 -v "$stack:/boot-plugins:ro" \
  --entrypoint bash "$IMAGE" /boot-plugins/boot-all.sh >"$work/log" 2>&1 || status=$?
if [ "$status" -eq 124 ]; then
  docker stop -t 60 "$container" >/dev/null 2>&1 || true
fi
printf 'container exit status %s\n' "$status"

# One log per boot, from its "== boot" line to the next.
awk -v dir="$work" '/^== boot / { file = dir "/" $3 ".log"; next } file { print > file }' "$work/log"
for name in seed shipped control no-listener no-sweep; do
  [ -s "$work/$name.log" ] || { printf '::error::the %s boot left no log:\n' "$name"; tail -n 30 "$work/log"; exit 1; }
done

logged() { grep -qF -- "$2" "$work/$1.log"; }
show() { grep -E 'RiftalDifficulty|seed-probe|probe\[|Done \(|selftest-exit' "$work/$1.log" || true; }

# $1 the boot's name
clean() {
  ! grep -qE "$ERRORS" "$work/$1.log" \
    && grep -qE 'Done \(' "$work/$1.log" \
    && logged "$1" "selftest-exit $1 0"
}

printf '\n== seed: two levels that store peaceful and hard\n'
show seed
logged seed 'seed-probe stored alpha=0 beta=3' \
  && pass "alpha stores 0 (peaceful) and beta stores 3 (hard), neither normal" \
  || fail "the seed boot did not store peaceful and hard"
clean seed && pass "the seed boot is clean" || fail "the seed boot logged an error or did not stop cleanly"

printf '\n== shipped: RiftalDifficulty pins both levels\n'
show shipped
clean shipped && pass "shipped: the boot is clean" || fail "shipped: the boot logged an error or did not stop cleanly"
logged shipped 'probe[shipped] enabled alpha=2 server=2' \
  && pass "shipped: the level loaded at boot reads normal" \
  || fail "shipped: the level loaded at boot does not read normal"
logged shipped 'probe[shipped] load-event beta=2' \
  && pass "shipped: a level loaded later reads normal to the listeners that run last" \
  || fail "shipped: a level loaded later does not read normal in its load event"
logged shipped 'probe[shipped] later beta=2' \
  && pass "shipped: a level loaded later reads normal" \
  || fail "shipped: a level loaded later does not read normal"
logged shipped 'level alpha: stored difficulty 0, running difficulty 2' \
  && pass "shipped: the plugin logs alpha stored 0 and running 2" \
  || fail "shipped: the plugin did not log alpha's stored and running difficulty"
logged shipped 'level beta: stored difficulty 3, running difficulty 2' \
  && pass "shipped: the plugin logs beta stored 3 and running 2" \
  || fail "shipped: the plugin did not log beta's stored and running difficulty"

printf '\n== control: no plugin, the levels read what they store\n'
show control
clean control && pass "control: the boot is clean" || fail "control: the boot logged an error or did not stop cleanly"
logged control 'probe[control] enabled alpha=0 server=2' \
  && pass "control: alpha reads 0 though the server's own difficulty is 2" \
  || fail "control: alpha did not read its stored 0 beside a server difficulty of 2"
logged control 'probe[control] later beta=3' \
  && pass "control: a level loaded later reads its stored 3" \
  || fail "control: a level loaded later did not read its stored 3"

printf '\n== no-listener: only the levels loaded at enable are pinned\n'
show no-listener
clean no-listener && pass "no-listener: the boot is clean" || fail "no-listener: the boot logged an error or did not stop cleanly"
logged no-listener 'probe[no-listener] enabled alpha=2' \
  && logged no-listener 'probe[no-listener] later beta=3' \
  && pass "no-listener: alpha reads normal and the level loaded later reads hard, and the shipped checks fail on it" \
  || fail "no-listener: the copy without the load listener did not leave the later level at its stored 3"

printf '\n== no-sweep: only a level loaded later is pinned\n'
show no-sweep
clean no-sweep && pass "no-sweep: the boot is clean" || fail "no-sweep: the boot logged an error or did not stop cleanly"
logged no-sweep 'probe[no-sweep] enabled alpha=0' \
  && logged no-sweep 'probe[no-sweep] later beta=2' \
  && pass "no-sweep: alpha reads peaceful and the level loaded later reads normal, and the shipped checks fail on it" \
  || fail "no-sweep: the copy without the sweep did not leave alpha at its stored 0"

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed: every level runs on normal difficulty from boot, whatever it stores.\n' "$PASSES"

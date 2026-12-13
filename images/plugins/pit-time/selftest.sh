#!/usr/bin/env bash
# Self-test that RiftalPitTime holds the level named pit at 12000, on the server
# and in the client's own day cycle (riftal-infra#1733).
#
# One container of the pinned core image boots the real core eleven times. A
# seed boot makes the data folder: pit stores 5000 and a second level named
# other stores 7000. Each later boot starts from its own copy of it, except
# restart, which starts from what shipped left behind. ReadProbe logs the levels'
# times, and RuleProbe logs what core sends a player standing in for a client:
#   shipped      pit reads 12000 at enable and still after thirty ticks, and
#                other, loaded beside it, advances.
#   restart      the same data folder again: pit stored 12000 and stays there.
#   control      no plugin: pit reads its stored 5000 and advances.
#   no-stop      a copy that sets the time and never stops the clock: advances.
#   no-sweep     a copy that holds only a level loaded later: pit reads 5000.
#   late         other is the default level and pit loads ten ticks in.
#   no-listener  that boot with a copy that holds only the levels loaded at
#                enable: pit loads at 5000 and advances.
#   nopit        no level named pit anywhere: the plugin logs and holds nothing.
#   rule         a join and each teleport between pit and other: which game rule
#                and which time the player is sent.
#   no-leave     a copy that never starts the client's cycle again on leaving.
# The stored values differ from 12000 and nothing else in a boot stops a clock,
# so each control shows the reading can fail.
#
# The player in rule is built without a socket, and the packets are the objects
# core would encode. No client has joined and nothing here was decoded by one.
#
# Runs the pinned core image from ../../core-image.sha, present only on the
# self-hosted runners' Docker daemon. It publishes no port and keeps nothing:
# the data folders are the container's own, removed with it.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$DIR/../RiftalPitTime.php"
. "$DIR/../../core-image.sh"
core_image || { printf 'the pit time pin was never checked\n'; exit 1; }
IMAGE="$CORE_IMAGE"
ERRORS='CRITICAL|EMERGENCY|Exception|Stack trace|Fatal error'

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=39
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stack="$work/stack"
mkdir "$stack"
cp "$PLUGIN" "$DIR/SeedProbe.php" "$DIR/ReadProbe.php" "$DIR/RuleProbe.php" "$stack/"

# $1 the control's name, $2 the text of the plugin to replace, $3 what replaces it
mutant() {
  grep -qF "$2" "$PLUGIN" \
    || { printf '::error::RiftalPitTime.php no longer holds the text the %s control replaces\n' "$1"; exit 1; }
  while IFS= read -r line; do
    printf '%s\n' "${line//"$2"/"$3"}"
  done <"$PLUGIN" >"$stack/$1.php"
  if cmp -s "$stack/$1.php" "$PLUGIN"; then
    printf '::error::the %s control did not change RiftalPitTime.php\n' "$1"
    exit 1
  fi
}
mutant no-stop '$world->stopTime();' ''
mutant no-sweep '$this->hold($world);' ''
mutant no-listener '$this->hold($event->getWorld());' ''
mutant no-leave 'return $leaving ? true : null;' 'return null;'

cat >"$stack/boot-all.sh" <<'BOOT'
#!/usr/bin/env bash
set -uo pipefail
cd /opt/pocketmine

# $1 the boot's name, $2 its data folder, $3 its default level, $4 a level the
# probe loads ten ticks in or empty, then source:target pairs naming the plugins
# to load from /boot-plugins.
boot() {
  local name="$1" data="$2" level="$3" load="$4" roster="/tmp/roster-$1" status=0 pair
  shift 4
  mkdir "$roster"
  for pair in "$@"; do
    cp "/boot-plugins/${pair%%:*}" "$roster/${pair#*:}"
  done
  printf '== boot %s\n' "$name"
  PITTIME_SELFTEST_VARIANT="$name" PITTIME_SELFTEST_LOAD="$load" timeout 120 php PocketMine-MP.phar --no-wizard \
    "--data=$data" "--plugins=$roster" "--level-name=$level" --level-type=flat \
    --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 2>&1 || status=$?
  printf 'selftest-exit %s %s\n' "$name" "$status"
}

PLUGIN=RiftalPitTime.php:RiftalPitTime.php
READ=ReadProbe.php:ReadProbe.php
RULE=RuleProbe.php:RuleProbe.php

boot seed /tmp/seed pit "" SeedProbe.php:SeedProbe.php
for name in shipped control no-stop no-sweep late no-listener nopit rule no-leave; do
  cp -r /tmp/seed "/tmp/data-$name"
done
boot shipped /tmp/data-shipped pit other "$PLUGIN" "$READ"
boot restart /tmp/data-shipped pit other "$PLUGIN" "$READ"
boot control /tmp/data-control pit other "$READ"
boot no-stop /tmp/data-no-stop pit other no-stop.php:RiftalPitTime.php "$READ"
boot no-sweep /tmp/data-no-sweep pit other no-sweep.php:RiftalPitTime.php "$READ"
boot late /tmp/data-late other pit "$PLUGIN" "$READ"
boot no-listener /tmp/data-no-listener other pit no-listener.php:RiftalPitTime.php "$READ"
boot nopit /tmp/data-nopit other "" "$PLUGIN" "$READ"
boot rule /tmp/data-rule pit "" "$PLUGIN" "$RULE"
boot no-leave /tmp/data-no-leave pit "" no-leave.php:RiftalPitTime.php "$RULE"
BOOT
chmod -R a+rX "$stack"

container="riftal_selftest_pittime_$$_$RANDOM"
status=0
timeout 600 docker run --rm --pull never --name "$container" -m 2g --cpus 2 -v "$stack:/boot-plugins:ro" \
  --entrypoint bash "$IMAGE" /boot-plugins/boot-all.sh >"$work/log" 2>&1 || status=$?
if [ "$status" -eq 124 ]; then
  docker stop -t 60 "$container" >/dev/null 2>&1 || true
fi
printf 'container exit status %s\n' "$status"

# One log per boot, from its "== boot" line to the next.
awk -v dir="$work" '/^== boot / { file = dir "/" $3 ".log"; next } file { print > file }' "$work/log"
for name in seed shipped restart control no-stop no-sweep late no-listener nopit rule no-leave; do
  [ -s "$work/$name.log" ] || { printf '::error::the %s boot left no log:\n' "$name"; tail -n 30 "$work/log"; exit 1; }
done

logged() { grep -qF -- "$2" "$work/$1.log"; }
matched() { grep -qE -- "$2" "$work/$1.log"; }
show() { grep -E 'RiftalPitTime|seed-probe|probe\[|rule-probe|Done \(|selftest-exit' "$work/$1.log" || true; }

# $1 the boot's name
clean() {
  ! grep -qE "$ERRORS" "$work/$1.log" \
    && grep -qE 'Done \(' "$work/$1.log" \
    && logged "$1" "selftest-exit $1 0"
}

# $1 the boot's name, $2 the text its log must hold, $3 what that shows
expect() {
  if logged "$1" "$2"; then pass "$1: $3"; else fail "$1: $3 (the log lacks: $2)"; fi
}

# $1 the boot's name, $2 the pattern its log must match, $3 what that shows
expect_match() {
  if matched "$1" "$2"; then pass "$1: $3"; else fail "$1: $3 (the log lacks a match for: $2)"; fi
}

# $1 the boot's name
expect_clean() {
  if clean "$1"; then pass "$1: the boot is clean"; else fail "$1: the boot logged an error or did not stop cleanly"; fi
}

printf '\n== seed: pit stores 5000 and other stores 7000\n'
show seed
expect_clean seed
expect seed 'seed-probe stored pit=5000 other=7000' "neither stored time is the one RiftalPitTime holds"

printf '\n== shipped: pit is held, another level still advances\n'
show shipped
expect_clean shipped
expect shipped 'level pit: stored time 5000, held at 12000' "the plugin logs the stored time and the held one"
expect shipped 'probe[shipped] enabled pit=12000 other=none' "pit reads 12000 as soon as the plugins are enabled"
expect shipped 'probe[shipped] after pit time=12000 moved=no' "pit still reads 12000 thirty ticks in"
expect_match shipped 'probe\[shipped\] after other time=[0-9]+ moved=yes' "a level loaded beside it still advances"
held="$(grep -cE 'level [a-z]+: stored time' "$work/shipped.log" || true)"
if [ "$held" -eq 1 ]; then
  pass "shipped: the plugin held one level and logged nothing for the other"
else
  fail "shipped: the plugin logged $held levels, not one"
fi

printf '\n== restart: the data folder shipped left behind\n'
show restart
expect_clean restart
expect restart 'level pit: stored time 12000, held at 12000' "pit is stored at 12000 and held there again"
expect restart 'probe[restart] after pit time=12000 moved=no' "pit still reads 12000 thirty ticks into the second boot"

printf '\n== control: no plugin\n'
show control
expect_clean control
expect control 'probe[control] enabled pit=5000 other=none' "pit reads the 5000 it stores"
expect_match control 'probe\[control\] after pit time=[0-9]+ moved=yes' "pit advances, so the shipped reading can fail"

printf '\n== no-stop: the time is set and the clock is never stopped\n'
show no-stop
expect_clean no-stop
expect no-stop 'probe[no-stop] enabled pit=12000 other=none' "pit reads 12000 at enable"
expect_match no-stop 'probe\[no-stop\] after pit time=[0-9]+ moved=yes' "pit advances, and the shipped checks fail on it"

printf '\n== no-sweep: only a level loaded later is held\n'
show no-sweep
expect_clean no-sweep
expect no-sweep 'probe[no-sweep] enabled pit=5000 other=none' "pit loaded at boot reads 5000, and the shipped checks fail on it"

printf '\n== late: pit loads after the plugins are enabled\n'
show late
expect_clean late
expect late 'probe[late] load-event pit=12000' "pit reads 12000 in its load event, to the listeners that run last"
expect late 'probe[late] after pit time=12000 moved=no' "pit still reads 12000 thirty ticks in"
expect late 'level pit: stored time 5000, held at 12000' "the plugin logs the stored time and the held one"

printf '\n== no-listener: only the levels loaded at enable are held\n'
show no-listener
expect_clean no-listener
expect no-listener 'probe[no-listener] load-event pit=5000' "pit loaded later reads 5000, and the shipped checks fail on it"

printf '\n== nopit: no level named pit\n'
show nopit
expect_clean nopit
expect_match nopit 'probe\[nopit\] after other time=[0-9]+ moved=yes' "the one level there advances"
if grep -qE 'level [a-z]+: stored time' "$work/nopit.log"; then
  fail "nopit: the plugin held a level though none is named pit"
else
  pass "nopit: the plugin held nothing and logged no level"
fi

printf '\n== rule: what a player is sent\n'
show rule
expect_clean rule
expect rule 'rule-probe join-pit sent=rule dodaylightcycle=0,time 12000' "a join in pit stops the client's cycle, then sends 12000"
expect rule 'rule-probe join-other sent=none' "a join in another level sends nothing"
expect rule 'rule-probe join-pit-disconnected sent=none' "a player already gone is sent nothing"
expect rule 'rule-probe pit-to-other sent=rule dodaylightcycle=1' "leaving pit starts the client's cycle again"
expect rule 'rule-probe other-to-pit sent=rule dodaylightcycle=0' "reaching pit stops the client's cycle"
expect rule 'rule-probe pit-to-pit sent=none' "moving inside pit sends nothing"
expect rule 'rule-probe other-to-pit-refused sent=none' "a refused teleport sends nothing"
expect rule 'rule-probe table join>pit=0 join>other=none pit>pit=none pit>other=1 other>pit=0 other>third=none' "the choice for each pair of levels"

printf '\n== no-leave: the cycle is never started again\n'
show no-leave
expect_clean no-leave
expect no-leave 'rule-probe pit-to-other sent=none' "leaving pit sends nothing, and the shipped checks fail on it"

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
printf 'all %s assertions passed: pit is held at 12000 on the server and in the client, across a restart.\n' "$PASSES"

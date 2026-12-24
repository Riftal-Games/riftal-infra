#!/usr/bin/env bash
# Self-test for the retention rule of backup.sh (riftal-infra#1888). It lifts
# retention_prune out of the script, between its marker lines, and runs two
# simulated weeks of set names in memory: four scheduled runs a day and three
# deploys on day 5, two sets each. No database, no container, no directory.
# RETENTION_SCRIPT names another copy of backup.sh, so a mutated one can be judged.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${RETENTION_SCRIPT:-$DIR/backup.sh}"
KEEP=10 DAYS=7 SIMULATED=14
FAILURES=0

fn="$(sed -n '/^# retention begin$/,/^# retention end$/p' "$SRC")"
[ -n "$fn" ] || { echo "FAIL no retention block in $SRC"; exit 1; }
eval "$fn"

fail() { printf 'FAIL %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
pass() { printf 'ok   %s\n' "$1"; }
# $1 a label, $2 expected text, $3 actual text
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected [$2] got [$3]"; fi; }
# MMDD.HHMM of each name given, on one line.
short() {
  local n out=""
  for n in "$@"; do out+="${n:4:4}.${n:9:4} "; done
  printf '%s' "$out"
}
# $1 a day, $2 a time. A name as backup.sh makes it.
setname() { printf '%sT%s123456789Z' "$1" "$2"; }
# The names that survive: $1 keep, $2 days, $3 today, then the names, oldest first.
survivors() {
  local keep="$1" days="$2" today="$3" gone n
  shift 3
  gone="$(printf '%s\n' "$@" | retention_prune "$keep" "$days" "$today")"
  for n in "$@"; do [[ $'\n'"$gone"$'\n' == *$'\n'"$n"$'\n'* ]] || printf '%s\n' "$n"; done
}
# $1 a day number from 1. Day 1 is 2026-12-01.
day_of() { printf '2026120%s' "$1"; }

busy=(000500 060500 084500 091200 101500 103000 120500 131000 133500 180500)
plain=(000500 060500 120500 180500)

# $1 the last day to simulate. Prints each run's survivors and sets $LEFT.
simulate() {
  local last="$1" n d start hms ed count day_text
  local -a names=() stamps
  local -A ever=()
  LEFT=()
  for ((n = 1; n <= last; n++)); do
    d="$(printf '202612%02d' "$n")"
    start=$((20261200 + n - DAYS + 1))
    stamps=("${plain[@]}")
    if [ "$n" = 5 ]; then stamps=("${busy[@]}"); fi
    for hms in "${stamps[@]}"; do
      names+=("$(setname "$d" "$hms")")
      ever[$d]=1
      mapfile -t names < <(survivors "$KEEP" "$DAYS" "$d" "${names[@]}")
      count="${#names[@]}"
      [ "$QUIET" = 1 ] || printf '  after %s %s: %2s: %s\n' "$d" "$hms" "$count" "$(short "${names[@]}")"
      [ "$count" -le $((KEEP + DAYS - 1)) ] || fail "more than $((KEEP + DAYS - 1)) sets after $d $hms"
      day_text="${names[*]}"
      for ed in "${!ever[@]}"; do
        if [ "$ed" -ge "$start" ] && [[ "$day_text" != *"$ed"T* ]]; then fail "day $ed has no set after $d $hms"; fi
      done
    done
  done
  LEFT=("${names[@]}")
}

printf '== two simulated weeks, newest %s and one a day for %s days\n' "$KEEP" "$DAYS"
QUIET=0
simulate "$SIMULATED"
pass "every day of the last $DAYS days kept a set after every run, and no more than $((KEEP + DAYS - 1)) sets stood at once"
same "the sets standing after day $SIMULATED" \
  "1208.1805 1209.1805 1210.1805 1211.1805 1212.1205 1212.1805 1213.0005 1213.0605 1213.1205 1213.1805 1214.0005 1214.0605 1214.1205 1214.1805 " \
  "$(short "${LEFT[@]}")"
QUIET=1
simulate 7
same "after day 7 the busy day 5 is down to the newest ten's two and the day's newest, and every other day has its last set" \
  "1201.1805 1202.1805 1203.1805 1204.1805 1205.1335 1205.1805 1206.0005 1206.0605 1206.1205 1206.1805 1207.0005 1207.0605 1207.1205 1207.1805 " \
  "$(short "${LEFT[@]}")"

printf '\n== names that are not a set'"'"'s timestamp\n'
odd=(.keep 2026120T000000Z 20261201 manual-20261201 notes)
for n in 01 02 03 04 05 06 07 08 09 10 11 12; do odd+=("$(setname 20261207 "${n}0000")"); done
doomed="$(printf '%s\n' "${odd[@]}" | LC_ALL=C sort | retention_prune 10 7 20261207 | tr '\n' ' ')"
same "with days on, only the two oldest real sets go" "20261207T010000123456789Z 20261207T020000123456789Z " "$doomed"
doomed="$(printf '%s\n' "${odd[@]}" | LC_ALL=C sort | retention_prune 10 0 20261207 | tr '\n' ' ')"
same "with days off, the oldest names go whatever they are called" ".keep 20261201 20261207T010000123456789Z 20261207T020000123456789Z 20261207T030000123456789Z 20261207T040000123456789Z 20261207T050000123456789Z " "$doomed"

printf '\n== the day window\n'
four=("$(setname 20261129 120000)" "$(setname 20261130 120000)" "$(setname 20261201 120000)" "$(setname 20261202 120000)")
same "newest 1, 3 days from 1202 is 1130 to 1202: only 1129 goes" "1129.1200 " \
  "$(short $(printf '%s\n' "${four[@]}" | retention_prune 1 3 20261202))"
same "newest 0 and 0 days keeps nothing" "1129.1200 1130.1200 1201.1200 1202.1200 " \
  "$(short $(printf '%s\n' "${four[@]}" | retention_prune 0 0 20261202))"
same "newest 2 and 0 days keeps the newest two" "1129.1200 1130.1200 " \
  "$(short $(printf '%s\n' "${four[@]}" | retention_prune 2 0 20261202))"


# A copy of the script with one line changed must turn the suite red.
if [ -z "${RETENTION_SCRIPT:-}" ]; then
  printf '\n== mutated copies of the rule must fail\n'
  M="$(mktemp -d)"
  trap 'rm -rf "$M"' EXIT
  pids=() labels=()
  mutate() {
    local label="$1" from="$2" to="$3" n=${#pids[@]}
    if ! grep -qF -- "$from" "$DIR/backup.sh"; then fail "mutant '$label': the line it changes is gone from backup.sh"; return; fi
    FROM="$from" TO="$to" awk 'index($0, ENVIRON["FROM"]) { $0 = ENVIRON["TO"] } { print }' "$DIR/backup.sh" >"$M/$n.sh"
    if cmp -s "$DIR/backup.sh" "$M/$n.sh"; then fail "mutant '$label' changed nothing"; return; fi
    RETENTION_SCRIPT="$M/$n.sh" bash "${BASH_SOURCE[0]}" >"$M/$n.out" 2>&1 &
    pids+=($!) labels+=("$label")
  }
  mutate "no day keeps a set" 'if [ "$day" -ge "$cutoff" ]; then kept[$name]=1; fi' ':'
  mutate "the window is a day short" 'cutoff="$(date -u -d' 'cutoff="$(date -u -d "${today:0:4}-${today:4:2}-${today:6:2} -$((days - 2)) days" +%Y%m%d)" || return 1'
  mutate "one of the newest is dropped" 'if [ $((n - i)) -le "$keep" ]; then kept[$name]=1; fi' 'if [ $((n - i)) -lt "$keep" ]; then kept[$name]=1; fi'
  mutate "any name counts as a set" 'if [ "$days" -eq 0 ] || [[ "$name" =~ ^[0-9]{8}T[0-9]{6}[0-9]*Z$ ]]; then sets+=("$name"); fi' 'sets+=("$name")'
  mutate "a day keeps its oldest set" 'seen_day[$day]=1' 'seen_day[$day]=1; for ((j = 0; j < n; j++)); do if [ "${sets[j]:0:8}" = "$day" ]; then name="${sets[j]}"; break; fi; done'
  for i in "${!pids[@]}"; do
    if wait "${pids[i]}"; then fail "mutant '${labels[i]}' passed the suite"; else pass "mutant '${labels[i]}' turns the suite red"; fi
  done
  [ "$FAILURES" = 0 ] || { printf '\n%s retention checks failed\n' "$FAILURES"; exit 1; }
  printf '\nall retention checks passed\n'
fi

if [ "$FAILURES" != 0 ]; then
  printf '\n%s retention checks failed\n' "$FAILURES"
  exit 1
fi
[ -z "${RETENTION_SCRIPT:-}" ] || printf '\nall retention checks passed\n'

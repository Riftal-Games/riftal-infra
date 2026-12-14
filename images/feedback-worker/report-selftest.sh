#!/usr/bin/env bash
# Runs deploy/feedback-report.sh against the MySQL container of selftest.sh,
# whose schema is riftal-game's own migrations, and checks what it prints: the
# safety records first and grouped by account, an unalerted one whatever its
# age, the mentioned names, and no control character, line break or mark that
# moves a terminal. Every text in the fixtures is a made-up canary.
#   report-selftest.sh <container> <schema> <feedback-report.sh>
# DOCKER names the container CLI.
set -euo pipefail

NAME="$1"
SCHEMA="$2"
REPORT="$3"
DOCKER="${DOCKER:-docker}"

PASSES=0
FAILURES=0
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

root() { "$DOCKER" exec -i -e MYSQL_PWD=root "$NAME" mysql -h127.0.0.1 -uroot --default-character-set=utf8mb4 "$SCHEMA" "$@"; }
# report <env assignment>... -- <argument>...
report() {
  local env=()
  while [ "$1" != -- ]; do env+=(-e "$1"); shift; done
  shift
  "$DOCKER" exec -i -e MYSQL_HOST=127.0.0.1 -e MYSQL_PASSWORD=root -e MYSQL_DATABASE="$SCHEMA" "${env[@]}" "$NAME" bash -s -- "$@" <"$REPORT"
}

# The escape, a line break, a carriage return and a right-to-left override
# inside a text, and in a name.
HOSTILE="CONCAT('hostile', UNHEX('1B'), '[31m red', CHAR(10), 'second line', CHAR(13), 'back', UNHEX('E280AE'), 'drawkcab')"

root <<SQL
DELETE FROM feedback_conversation;
INSERT IGNORE INTO accounts (id, uuid, username, created_at) VALUES
  (7771001, UUID(), 'Alpha', '2026-01-01'), (7771002, UUID(), 'Beta', '2026-01-01'), (7771003, UUID(), 'Gamma', '2026-01-01'),
  (7771004, UUID(), CONCAT('Evil', UNHEX('1B'), '[31m', UNHEX('E280AE'), 'Name'), '2026-01-01');
INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question) VALUES
  ('r1', 7771001, 'i1', 'ai', 'saved', 'MORE'), ('r2', 7771001, 'i1', 'ai', 'saved', 'MORE'), ('r3', 7771002, 'i1', 'ai', 'saved', 'MORE'),
  ('r4', 7771003, 'i1', 'ai', 'saved', 'MORE'), ('r5', 7771004, 'i1', 'ai', 'saved', 'MORE'), ('r6', 7771002, 'i1', 'ai', 'saved', 'MORE'),
  ('r7', 7771003, 'i1', 'ai', 'saved', 'MORE');
INSERT INTO feedback_record (conversation_id, account_id, source, safety, safety_source, safety_at, notified_at, unsent_since, created_at, text, matched_account_ids) VALUES
  ('r1', 7771001, 'safety', 'distress', 'list', NOW(3) - INTERVAL 1 DAY, NOW(3), NULL, NOW(3) - INTERVAL 1 DAY, $HOSTILE, NULL),
  ('r2', 7771001, 'safety', 'harm_by_other', 'model', NOW(3) - INTERVAL 2 HOUR, NULL, NOW(3) - INTERVAL 2 HOUR, NOW(3) - INTERVAL 2 HOUR, 'canary second', '[7771002, 7771004]'),
  ('r3', 7771002, 'safety', 'distress', 'list', NOW(3) - INTERVAL 40 DAY, NOW(3) - INTERVAL 40 DAY, NULL, NOW(3) - INTERVAL 40 DAY, 'canary old and alerted', NULL),
  ('r4', 7771003, 'safety', 'distress', 'list', NOW(3) - INTERVAL 40 DAY, NULL, NOW(3) - INTERVAL 40 DAY, NOW(3) - INTERVAL 40 DAY, 'canary old and unalerted', NULL),
  ('r5', 7771004, 'safety', 'distress', 'list', NOW(3), NOW(3), NULL, NOW(3), 'canary today', NULL);
INSERT INTO feedback_record (conversation_id, account_id, source, kind, area, severity, summary, text, created_at) VALUES
  ('r6', 7771002, 'ai', 'bug', 'mines', 'high', 'a summary', 'canary other', NOW(3) - INTERVAL 2 DAY),
  ('r7', 7771003, 'plain', NULL, NULL, 'none', NULL, 'canary older plain', NOW(3) - INTERVAL 30 DAY);
SQL

out="$(report -- 7)" || fail "the report did not run: $out"
lines="$(printf '%s\n' "$out" | wc -l)"
safety="$(printf '%s\n' "$out" | grep -n 'SAFETY RECORDS' | cut -d: -f1)"
other="$(printf '%s\n' "$out" | grep -n 'OTHER RECORDS' | cut -d: -f1)"

if [ -n "$safety" ] && [ -n "$other" ] && [ "$safety" -lt "$other" ] && ! printf '%s\n' "$out" | sed -n "1,${safety}p" | grep -q 'canary'; then
  pass "the safety records come before the others"
else
  fail "the sections are not in order: $out"
fi

# Alpha holds two, Evil Name one from today and Gamma one older than the 7 days that no alert covers.
expected="$(printf '%s\n' 'account Alpha (7771001): 2 records, 1 not alerted' 'account Evil [31m Name (7771004): 1 record, 0 not alerted' 'account Gamma (7771003): 1 record, 1 not alerted')"
if [ "$(printf '%s\n' "$out" | grep '^account ')" = "$expected" ]; then
  pass "one line for each account with a record to show, the most records first, then the newest"
else
  fail "the account lines are not as expected: $(printf '%s\n' "$out" | grep '^account ')"
fi

if printf '%s\n' "$out" | grep -q 'canary old and unalerted' && ! printf '%s\n' "$out" | grep -q 'canary old and alerted'; then
  pass "an old safety record is listed while no alert covers it, and not once one does"
else
  fail "the old safety records are not as expected"
fi

if printf '%s\n' "$out" | grep -q 'harm_by_other by model, NOT ALERTED: canary second \[mentions: Beta, Evil \[31m Name\]' &&
  printf '%s\n' "$out" | grep -q ' distress by list, alerted '; then
  pass "a record says whether it was alerted, how it was flagged and which accounts it mentions by name"
else
  fail "the record lines are not as expected: $out"
fi

# One line each: the heading, two section titles, 3 account lines, 4 safety texts and 1 other record.
if [ "$lines" -eq 11 ]; then
  pass "a record is one line, whatever it holds"
else
  fail "the report has $lines lines, not 11: $out"
fi
if printf '%s\n' "$out" | grep -q 'hostile \[31m red second line back drawkcab'; then
  pass "control, format and separator characters in a text become one space"
else
  fail "the hostile text was not cleaned as expected: $out"
fi
if printf '%s\n' "$out" | LC_ALL=C grep -q '[[:cntrl:]]' || printf '%s\n' "$out" | LC_ALL=C grep -qF "$(printf '\342\200\256')"; then
  fail "the report holds a control character or a right-to-left override"
else
  pass "the report holds no control character and no right-to-left override"
fi

if printf '%s\n' "$out" | grep -q 'canary other' && ! printf '%s\n' "$out" | grep -q 'canary older plain' &&
  report -- 60 | grep -q 'canary older plain'; then
  pass "the other records are the last N days, and N is an argument"
else
  fail "the other records are not as expected"
fi

if report -- abc >/dev/null 2>&1 || report -- 0 >/dev/null 2>&1; then
  fail "a bad number of days was accepted"
else
  pass "a bad number of days is refused"
fi
if report MYSQL_PASSWORD= -- 7 >/dev/null 2>&1; then
  fail "a report with no password ran"
else
  pass "a report with no password is refused"
fi

printf '%s passed, %s failed\n' "$PASSES" "$FAILURES"
[ "$FAILURES" -eq 0 ] && [ "$PASSES" -eq 10 ]

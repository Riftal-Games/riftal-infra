#!/usr/bin/env bash
# Runs deploy/feedback-report.sh against the MySQL container of selftest.sh and
# checks what it prints. Every text in the fixtures is a made-up canary.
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
INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question) VALUES
  ('r8', 7771002, 'i1', 'ai', 'saved', 'MORE'), ('r9', 7771002, 'i1', 'ai', 'saved', 'MORE');
INSERT INTO feedback_record (conversation_id, account_id, source, kind, area, severity, summary, text, needs_human, created_at) VALUES
  ('r8', 7771002, 'ai', 'bug', 'mines', 'low', 'canary summary only', NULL, FALSE, NOW(3) - INTERVAL 3 DAY),
  ('r9', 7771002, 'plain', NULL, NULL, 'none', NULL, CONCAT(REPEAT('b', 1600), 'canary end of a long text'), TRUE, NOW(3) - INTERVAL 4 DAY);
SQL

# Help's turns: three AI answers, one of them steered, one local answer, one
# still queued with its question, and three that found no page. Of those, two
# keep their scrubbed question inside the 7 days, one is older than that, and
# one holds none, since a question with personal details is cleared.
root <<SQL
DELETE FROM help_turn;
INSERT INTO help_turn (public_id, account_id, book_sha, mode, state, text_api, status, entry_1, entry_2, language, injection, personal_details, created_at) VALUES
  (UUID(), 7771001, REPEAT('a', 64), 'ai', 'answered', NULL, 'answer', 'sell', 'ranks', 'en', FALSE, FALSE, NOW(3) - INTERVAL 1 DAY),
  (UUID(), 7771002, REPEAT('a', 64), 'ai', 'answered', NULL, 'partial', 'sell', NULL, 'en', FALSE, FALSE, NOW(3) - INTERVAL 1 DAY),
  (UUID(), 7771003, REPEAT('a', 64), 'local', 'local', NULL, NULL, NULL, NULL, NULL, FALSE, FALSE, NOW(3) - INTERVAL 1 DAY),
  (UUID(), 7771001, REPEAT('a', 64), 'ai', 'answered', 'canary help newest gap', 'none', NULL, NULL, 'es', FALSE, FALSE, NOW(3) - INTERVAL 2 HOUR),
  (UUID(), 7771002, REPEAT('a', 64), 'ai', 'answered', CONCAT('canary help hostile', UNHEX('1B'), '[31m x', CHAR(10), 'line two', UNHEX('E280AE'), 'rtl'), 'none', NULL, NULL, 'en', FALSE, FALSE, NOW(3) - INTERVAL 3 DAY),
  (UUID(), 7771003, REPEAT('a', 64), 'ai', 'answered', 'canary help old gap', 'none', NULL, NULL, 'en', FALSE, FALSE, NOW(3) - INTERVAL 40 DAY),
  (UUID(), 7771001, REPEAT('a', 64), 'ai', 'answered', NULL, 'answer', 'sell', NULL, 'en', TRUE, FALSE, NOW(3) - INTERVAL 1 HOUR),
  (UUID(), 7771002, REPEAT('a', 64), 'ai', 'queued', 'canary help queued question', NULL, NULL, NULL, NULL, FALSE, FALSE, NOW(3) - INTERVAL 1 MINUTE),
  (UUID(), 7771003, REPEAT('a', 64), 'ai', 'answered', NULL, 'none', NULL, NULL, 'en', FALSE, TRUE, NOW(3) - INTERVAL 1 DAY);
SQL

out="$(report -- 7)" || fail "the report did not run: $out"
lines="$(printf '%s\n' "$out" | sed '/^HELP$/,$d' | wc -l)"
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

# One line each: the heading, two section titles, 3 account lines, 4 safety texts and 3 other records.
if [ "$lines" -eq 13 ]; then
  pass "a record is one line, whatever it holds"
else
  fail "the report has $lines lines, not 13: $out"
fi
if printf '%s\n' "$out" | grep -q ': AI summary, unchecked: canary summary only$'; then
  pass "a record with no text shows its summary, marked as the AI's"
else
  fail "the record with no text is not as expected: $out"
fi
if printf '%s\n' "$out" | grep -q ' plain none \[NEEDS HUMAN\]: b\{1600\} \[cut\]$' && ! printf '%s\n' "$out" | grep -q 'canary end of a long text'; then
  pass "a record the worker could not read is marked, and a long text ends with a mark and no more than the room for three answers"
else
  fail "the long record is not as expected: $(printf '%s\n' "$out" | grep ' plain ' | cut -c1-120)"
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

# 150 safety records of 20,000 characters and one that mentions 60 accounts, whose names hold more than group_concat_max_len's 1024.
root <<SQL
INSERT IGNORE INTO accounts (id, uuid, username, created_at)
  WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60)
  SELECT 7773000 + i, UUID(), CONCAT('L', LPAD(i, 15, '0')), '2026-01-01' FROM n;
INSERT IGNORE INTO accounts (id, uuid, username, created_at) VALUES (7771005, UUID(), 'Flood', '2026-01-01');
INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question)
  WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 150)
  SELECT CONCAT('flood', LPAD(i, 4, '0')), 7771005, 'i1', 'ai', 'saved', 'MORE' FROM n;
INSERT INTO feedback_record (conversation_id, account_id, source, safety, safety_source, safety_at, notified_at, unsent_since, created_at, text, matched_account_ids)
  WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 150)
  SELECT CONCAT('flood', LPAD(i, 4, '0')), 7771005, 'safety', 'distress', 'list', NOW(3), NULL, NOW(3), NOW(3), REPEAT('x', 20000),
    IF(i = 1, (SELECT JSON_ARRAYAGG(7773000 + j) FROM (WITH RECURSIVE m (j) AS (SELECT 1 UNION ALL SELECT j + 1 FROM m WHERE j < 60) SELECT j FROM m) names), NULL)
  FROM n;
SQL
flood="$(report -- 7 2>&1)" || true
# Here-strings, since a pipe into grep -q would end on SIGPIPE under pipefail with this much output.
if [ "$(awk '/ by list, NOT ALERTED: xxxxxxxxxx/ && length > 20000' <<<"$flood" | wc -l)" -eq 150 ] &&
  grep -q '^account Flood (7771005): 150 records, 150 not alerted$' <<<"$flood" &&
  grep -q 'mentions: L000000000000001, .*L000000000000060\]' <<<"$flood"; then
  pass "a flood of long safety texts stops neither the safety section nor the mentioned names"
else
  fail "the flood was not listed whole: $(printf '%s\n' "$flood" | cut -c1-200 | head -5)"
fi

if report -- abc >/dev/null 2>&1 || report -- 0 >/dev/null 2>&1 || report MYSQL_PASSWORD= -- 7 >/dev/null 2>&1; then
  fail "a bad number of days or a missing password was accepted"
else
  pass "a bad number of days and a missing password are refused"
fi

help_part="$(printf '%s\n' "$out" | sed -n '/^HELP$/,$p')"
help_gaps="$(printf '%s\n' "$out" | sed -n '/^HELP GAPS$/,$p' | tail -n +2)"
if [ "$(printf '%s\n' "$help_part" | sed -n 2p)" = 'help: 8 asked, 3 AI answers, 1 local answers, 3 no answer, 1 steering attempts' ]; then
  pass "the help line counts what was asked, the AI's answers, the local answers, the questions with no answer and the steering attempts"
else
  fail "the help line is not as expected: $help_part"
fi
if [ "$(printf '%s\n' "$help_gaps" | wc -l)" -eq 2 ] && [ "$(printf '%s\n' "$help_gaps" | sed -n 1p | cut -d' ' -f3-)" = 'es: canary help newest gap' ] &&
  printf '%s\n' "$help_gaps" | sed -n 2p | grep -q 'en: canary help hostile \[31m x line two' && ! printf '%s\n' "$out" | grep -q 'canary help queued\|canary help old' &&
  [ "$(report -- 60 | grep -c 'canary help')" -eq 3 ]; then
  pass "the help gaps are the scrubbed questions no page answered, newest first, inside the days asked for"
else
  fail "the help gaps are not as expected: $help_gaps"
fi
if ! printf '%s\n' "$help_part" | grep -q 'Alpha\|Beta\|Gamma\|Evil\|777100'; then
  pass "the help part names no gamertag and no account"
else
  fail "the help part names an account: $help_part"
fi
# A login that can read only these columns of help_turn. MySQL refuses a
# statement that names any other, whether it selects it, joins on it or filters
# by it, so the report running to the same help part proves it touches none of them.
root <<SQL
DROP USER IF EXISTS 'report_probe'@'%';
CREATE USER 'report_probe'@'%' IDENTIFIED BY 'probe';
GRANT SELECT ON \`$SCHEMA\`.accounts TO 'report_probe'@'%';
GRANT SELECT ON \`$SCHEMA\`.feedback_record TO 'report_probe'@'%';
GRANT SELECT (id, state, status, injection, created_at, text_api, language) ON \`$SCHEMA\`.help_turn TO 'report_probe'@'%';
SQL
if probe="$(report MYSQL_USER=report_probe MYSQL_PASSWORD=probe -- 7 2>&1)" && [ "$(sed -n '/^HELP$/,$p' <<<"$probe")" = "$help_part" ]; then
  pass "the report prints the same help part with a login that cannot read help_turn's account, public id or typed words"
else
  fail "the report as a login without help_turn's account column: $(printf '%s\n' "$probe" | head -3)"
fi

printf '%s passed, %s failed\n' "$PASSES" "$FAILURES"
[ "$FAILURES" -eq 0 ] && [ "$PASSES" -eq 16 ]

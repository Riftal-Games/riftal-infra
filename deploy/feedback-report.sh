#!/usr/bin/env bash
# The report of spec 040 section 14: the feedback records of the last N days,
# safety records first and grouped by account, and every safety record no alert
# covers whatever its age. Read-only, as the root login of the `migrate` service.
#
#   docker compose --env-file <secrets file> -f deploy/production/compose.yaml \
#     run --rm migrate bash /opt/riftal/ops/deploy/feedback-report.sh [days]
#
# Everything a person typed, and every name, is cleaned again before it is
# printed: control, format and separator characters become one space, so a line
# holds one record and nothing in it moves a terminal. A record with no text
# shows its summary, marked as the AI's; [NEEDS HUMAN] means the worker could
# not read it, and [cut] that a text ran past 1,600 characters.
#
# Environment:
#   MYSQL_HOST, MYSQL_PASSWORD, MYSQL_DATABASE  required
#   MYSQL_PORT    default 3306
#   MYSQL_USER    default root
#
# Exit status: 0 printed; 2 the arguments or environment are wrong; else it could not be read.
set -euo pipefail
export LC_ALL=C

die() {
  echo "feedback-report.sh: $1" >&2
  exit 2
}

for name in MYSQL_HOST MYSQL_PASSWORD MYSQL_DATABASE; do
  [ -n "${!name:-}" ] || die "$name is not set"
done
days="${1:-7}"
[[ $days =~ ^[0-9]{1,3}$ ]] && [ "$days" -ge 1 ] || die "the number of days is a whole number from 1 to 999"

# The characters of Unicode's control, format, line and paragraph separator
# classes, which hold the escape, the line breaks and the bidirectional marks.
UNSEEN='[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]+'
clean() { echo "REGEXP_REPLACE(IFNULL($1, ''), '$UNSEEN', ' ')"; }

# The words of a record, cleaned to at most $2 characters when it is given. A
# record whose words were deleted shows its summary, marked as the AI's.
shown() {
  local words="$1.text"
  [ -z "${2:-}" ] || words="LEFT($1.text, $2)"
  clean "IF(NULLIF($1.text, '') IS NULL, CONCAT('AI summary, unchecked: ', IFNULL($1.summary, '')), $words)"
}

needs_human() { echo "IF($1.needs_human, ' [NEEDS HUMAN]', '')"; }

# Room for three answers of 500 characters.
CUT=1600

MYSQL_PWD="$MYSQL_PASSWORD" mysql --host="$MYSQL_HOST" --port="${MYSQL_PORT:-3306}" --user="${MYSQL_USER:-root}" \
  --database="$MYSQL_DATABASE" --default-character-set=utf8mb4 --max-allowed-packet=64M --raw -N -B <<SQL
SET SESSION time_zone = '+00:00', sort_buffer_size = 16777216, group_concat_max_len = 1048576;
START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;
SELECT CONCAT('Feedback report, the last $days days and every safety record no alert covers, in UTC');
SELECT 'SAFETY RECORDS';
WITH s AS (
  SELECT * FROM feedback_record
  WHERE source = 'safety' AND (safety_at > UTC_TIMESTAMP() - INTERVAL $days DAY OR notified_at IS NULL)
), g AS (
  SELECT account_id, COUNT(*) AS n, SUM(notified_at IS NULL) AS unsent, MAX(safety_at) AS last FROM s GROUP BY account_id
), mentioned AS (
  SELECT f.id, GROUP_CONCAT($(clean "m.username") ORDER BY m.id SEPARATOR ', ') AS names
  FROM feedback_record f JOIN JSON_TABLE(f.matched_account_ids, '\$[*]' COLUMNS (account BIGINT UNSIGNED PATH '\$')) j ON TRUE JOIN accounts m ON m.id = j.account
  WHERE f.id IN (SELECT id FROM s)
  GROUP BY f.id
)
SELECT line FROM (
  SELECT g.n, g.last, g.account_id, 0 AS part, '' AS made,
    CONCAT('account ', $(clean "a.username"), ' (', g.account_id, '): ', g.n, IF(g.n = 1, ' record, ', ' records, '), g.unsent, ' not alerted') AS line
  FROM g LEFT JOIN accounts a ON a.id = g.account_id
  UNION ALL
  SELECT g.n, g.last, s.account_id, 1, CAST(s.created_at AS CHAR),
    CONCAT('  ', s.created_at, ' ', s.safety, ' by ', s.safety_source, ', ', IF(s.notified_at IS NULL, 'NOT ALERTED', CONCAT('alerted ', s.notified_at)), $(needs_human s),
      ': ', $(shown s), IFNULL(CONCAT(' [mentions: ', mn.names, ']'), ''))
  FROM s JOIN g ON g.account_id = s.account_id LEFT JOIN mentioned mn ON mn.id = s.id
) x ORDER BY n DESC, last DESC, account_id, part, made;
SELECT 'OTHER RECORDS';
SELECT CONCAT(r.created_at, ' ', r.source, IFNULL(CONCAT(' ', r.kind), ''), IFNULL(CONCAT(' ', r.area), ''), IFNULL(CONCAT(' ', r.severity), ''), $(needs_human r),
  ': ', $(shown r "$CUT"), IF(CHAR_LENGTH(r.text) > $CUT, ' [cut]', ''))
FROM feedback_record r
WHERE r.source <> 'safety' AND r.created_at > UTC_TIMESTAMP() - INTERVAL $days DAY
ORDER BY r.created_at DESC, r.id DESC;
SELECT 'HELP';
SELECT CONCAT('help: ', COUNT(*), ' asked, ', IFNULL(SUM(state = 'answered' AND status IN ('answer', 'partial')), 0), ' AI answers, ',
  IFNULL(SUM(state = 'local'), 0), ' local answers, ', IFNULL(SUM(status = 'none'), 0), ' no answer, ', IFNULL(SUM(injection), 0), ' steering attempts')
FROM help_turn
WHERE created_at > UTC_TIMESTAMP() - INTERVAL $days DAY;
SELECT 'HELP GAPS';
SELECT CONCAT(h.created_at, ' ', IFNULL(h.language, 'un'), ': ', $(clean "LEFT(h.text_api, $CUT)"), IF(CHAR_LENGTH(h.text_api) > $CUT, ' [cut]', ''))
FROM help_turn h
WHERE h.status = 'none' AND h.text_api IS NOT NULL AND h.created_at > UTC_TIMESTAMP() - INTERVAL $days DAY
ORDER BY h.created_at DESC, h.id DESC;
COMMIT;
SQL

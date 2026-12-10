#!/usr/bin/env bash
# The census of serialised rare items (riftal-pm spec 035): reads rare_ledger
# against the rows that hold an item, which are stash slots, gang vault slots
# and listings nobody has collected. Read-only, as the `census` login
# ../migrations/run-migrations.sh provisions (README.md, Rare census).
#
# It prints every serial held more than once, every `stored` serial that no row
# holds, and the serials minted and burned per cap day, shard and material
# beside the shard's cap. Everything is read in one consistent snapshot, so an
# item moving between two storages is never counted in both.
#
# No plugin moves a serial in the same transaction as its item: a deposit marks
# it `stored` before the row is written, and a withdrawal empties the row before
# marking it `live`. A `stored` serial with no row can therefore be a move in
# flight, or an item a failure destroyed, and does not change the exit status.
#
# Environment:
#   MYSQL_HOST, MYSQL_PASSWORD, MYSQL_DATABASE  required
#   MYSQL_PORT    default 3306
#   MYSQL_USER    default census
#   RARES_CONFIG  required, RiftalRares' config.yml: its shard caps and its day
#                 rollover are the ones the running build enforces
#
# Exit status: 0 no serial is held twice; 1 one is; 2 the census could not run,
# or a row holding a serial is not a readable item, so it is never a pass.
set -euo pipefail
export LC_ALL=C

die() {
  echo "rare-census.sh: $1" >&2
  exit 2
}

for name in MYSQL_HOST MYSQL_PASSWORD MYSQL_DATABASE RARES_CONFIG; do
  [ -n "${!name:-}" ] || die "$name is not set"
done
[ -r "$RARES_CONFIG" ] || die "cannot read $RARES_CONFIG"

# setting <section, or empty for a top-level key> <key>
setting() {
  awk -v section="$1" -v key="$2:" '
    { sub(/\r$/, "") }
    /^[^ \t#]/ { top = $1; if (section == "" && $1 == key) { value = $2; exit } next }
    section != "" && top == section ":" && $1 == key { value = $2; exit }
    END { gsub(/"/, "", value); print value }' "$RARES_CONFIG"
}

rollover="$(setting '' day_rollover_utc)"
[[ $rollover =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]] || die "$RARES_CONFIG has no day_rollover_utc of the form HH:MM"
rollover_minute=$((10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]}))

# The materials rare_ledger holds a row for, by their section of the config.
caps=
for entry in ember=riftal:riot_ember core=riftal:unstable_core; do
  cap="$(setting "${entry%%=*}" cap_shard_day)"
  [[ $cap =~ ^[0-9]+$ ]] || die "$RARES_CONFIG has no ${entry%%=*}.cap_shard_day"
  caps+="${entry#*=}=$cap "
done

rows="$(mktemp)"
trap 'rm -f "$rows"' EXIT

# The tag name riftal_serial (lib's RiftItems::SERIAL_TAG) in hex. Only an item
# whose bytes hold it can carry a serial.
serial_name=72696674616C5F73657269616C
day() { printf 'DATE(l.%s - INTERVAL %d MINUTE)' "$1" "$rollover_minute"; }

MYSQL_PWD="$MYSQL_PASSWORD" mysql --host="$MYSQL_HOST" --port="${MYSQL_PORT:-3306}" \
  --user="${MYSQL_USER:-census}" --database="$MYSQL_DATABASE" --max-allowed-packet=64M -N -B >"$rows" <<SQL ||
SET SESSION time_zone = '+00:00';
SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;
SELECT 'held', 'stash', CONCAT(account_id, ':', slot), HEX(item)
  FROM cell_stash_slots WHERE LOCATE(X'$serial_name', item) > 0 ORDER BY account_id, slot;
SELECT 'held', 'gang_vault', CONCAT(gang_id, ':', slot), HEX(item)
  FROM gang_vault_slots WHERE LOCATE(X'$serial_name', item) > 0 ORDER BY gang_id, slot;
-- A collected listing keeps its bytes though the item has left it.
SELECT 'held', 'auction_house', id, HEX(item_bytes)
  FROM listings WHERE collected_by_request_id IS NULL AND LOCATE(X'$serial_name', item_bytes) > 0 ORDER BY id;
SELECT 'stored', serial, material, stored_in, IFNULL(stored_ref, '-'), changed_at
  FROM rare_ledger WHERE state = 'stored' ORDER BY serial;
SELECT 'count', day, shard, material, SUM(minted), SUM(burned) FROM (
  SELECT $(day minted_at) AS day, IFNULL(s.shard, '-') AS shard, l.material, 1 AS minted, 0 AS burned
    FROM rare_ledger l LEFT JOIN rare_seeds s USING (seed_id)
  UNION ALL
  -- Nothing leaves \`burned\`, so changed_at is when it burned.
  SELECT $(day changed_at), IFNULL(s.shard, '-'), l.material, 0, 1
    FROM rare_ledger l LEFT JOIN rare_seeds s USING (seed_id) WHERE l.state = 'burned'
) moves GROUP BY day, shard, material ORDER BY day, shard, material;
SELECT 'end';
COMMIT;
SQL
  die "the database could not be read"

# A held item is walked tag by tag, since a player's own text (a book page, a
# custom name) can hold any bytes, the bytes of a serial tag included. The
# format is lib's ItemBytes: little-endian NBT. A container item holds its
# contents as item compounds, so every depth is walked, and each Count above a
# serial multiplies the items that carry it.
awk -F '\t' -v caps="$caps" -v serial_name="$serial_name" '
  BEGIN {
    digits = "0123456789ABCDEF"
    count_name = "436F756E74"
    n = split(caps, pair, " ")
    for (i = 1; i <= n; i++) { split(pair[i], kv, "="); cap[kv[1]] = kv[2] }
  }
  function byte(    v) {
    if (pos + 2 > len) { bad = 1; return 0 }
    v = (index(digits, substr(hex, pos + 1, 1)) - 1) * 16 + index(digits, substr(hex, pos + 2, 1)) - 1
    pos += 2
    return v
  }
  function num(size,    i, v, unit) {
    unit = 1
    for (i = 0; i < size; i++) { v += byte() * unit; unit *= 256 }
    return v + 0
  }
  function skip(size) { pos += 2 * size; if (pos > len) bad = 1 }
  function take(size,    s) { s = substr(hex, pos + 1, 2 * size); skip(size); return s }
  function payload(type, copies,    elem, size, i) {
    if (type == 1) skip(1)
    else if (type == 2) skip(2)
    else if (type == 3 || type == 5) skip(4)
    else if (type == 4 || type == 6) skip(8)
    else if (type == 7) skip(num(4))
    else if (type == 8) skip(num(2))
    else if (type == 9) {
      elem = byte(); size = num(4)
      for (i = 0; i < size && !bad; i++) payload(elem, copies)
    }
    else if (type == 10) compound(copies)
    else if (type == 11) skip(4 * num(4))
    else bad = 1
  }
  function compound(copies,    type, name, count) {
    count = 1
    while (!bad && (type = byte()) != 0) {
      name = take(num(2))
      if (type == 1 && name == count_name) count = byte()
      else if (type == 8 && name == serial_name) found(take(num(2)), copies * count)
      else payload(type, copies * count)
    }
  }
  # A value outside lib SERIAL_PATTERN is no serial to any plugin.
  function found(value, copies,    i, c, serial) {
    for (i = 1; i < length(value); i += 2) {
      c = sprintf("%c", (index(digits, substr(value, i, 1)) - 1) * 16 + index(digits, substr(value, i + 1, 1)) - 1)
      if (c !~ /^[A-Za-z0-9_-]$/) return
      serial = serial c
    }
    if (serial == "" || length(serial) > 64) return
    if (!(serial in held)) order[++serials] = serial
    held[serial] += copies
    where[serial] = where[serial] (where[serial] == "" ? "" : ", ") row (copies > 1 ? " x" copies : "")
  }
  $1 == "held" {
    row = $2 "/" $3; hex = $4; len = length(hex); pos = 0; bad = 0
    if (byte() != 10) bad = 1
    else { skip(num(2)); compound(1) }
    if (bad || pos != len) {
      printf "RARE CENSUS UNREADABLE: %s holds bytes that are not one NBT item\n", row
      unreadable++
    }
  }
  $1 == "stored" && !($2 in held) {
    printf "RARE CENSUS STORED WITH NO ROW: serial %s material %s stored_in=%s stored_ref=%s changed_at=%s\n", $2, $3, $4, $5, $6
    missing++
  }
  $1 == "count" {
    limit = ($4 in cap) ? cap[$4] : "none"
    printf "RARE CENSUS DAY: %s shard=%s %s minted=%d burned=%d shard_cap=%s%s\n", $2, $3, $4, $5, $6, limit,
      (limit != "none" && $5 + 0 > limit + 0 ? " OVER CAP" : "")
  }
  $1 == "end" { complete = 1 }
  END {
    if (!complete) { print "rare-census.sh: the database answer is incomplete" > "/dev/stderr"; exit 2 }
    for (i = 1; i <= serials; i++) {
      serial = order[i]
      if (held[serial] > 1) {
        printf "RARE CENSUS DOUBLED: serial %s is held %d times: %s\n", serial, held[serial], where[serial]
        doubled++
      }
    }
    printf "RARE CENSUS %s: %d doubled serial(s), %d stored serial(s) with no row, %d held serial(s), %d unreadable row(s)\n",
      (doubled || unreadable ? "FAIL" : "OK"), doubled, missing, serials, unreadable
    exit (doubled ? 1 : unreadable ? 2 : 0)
  }' "$rows" || {
  status=$?
  [ "$status" -eq 1 ] && exit 1
  exit 2
}

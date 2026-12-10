#!/usr/bin/env bash
# Self-test for rare-census.sh, against one throwaway mysql:8 container whose
# data lives in memory. The schema is rare-census-fixture.sql and the census
# login is provisioned by ../migrations/run-migrations.sh, as on a host. Every
# finding gets a fixture that must produce it, beside a clean one that must
# not. Files reach the container on stdin, so nothing is bind-mounted. DOCKER
# names the container CLI; RARE_CENSUS names another copy of the script.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKER="${DOCKER:-docker}"
CHECK="${RARE_CENSUS:-$SCRIPT_DIR/rare-census.sh}"
CONTAINER="riftal_smoke_census_$$_$(date +%s)"
DATABASE=riftal_smoke_census
CENSUS_PASSWORD=selftestcensus000000000000

# `docker stop` sends SIGTERM, which mysqld answers with a clean shutdown, and
# --rm removes the container once it exits.
cleanup() {
  "$DOCKER" stop -t 60 "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Item bytes as the pinned core writes them, from
# (new LittleEndianNbtSerializer())->write(new TreeRoot($item->nbtSerialize())),
# lib's ItemBytes::encode. The serial is the item's string tag riftal_serial.
# A nether star with serial-aaaa.
STAR=0a0000010500436f756e74010804004e616d6515006d696e6563726166743a6e65746865725f7374617202060044616d61676500000a0300746167080d0072696674616c5f73657269616c0b0073657269616c2d6161616100040f00504d4d504461746156657273696f6e010000000000000000
# The same serial beside a custom name and lore.
STAR_NAMED=0a0000010500436f756e74010804004e616d6515006d696e6563726166743a6e65746865725f7374617202060044616d61676500000a0300746167080d0072696674616c5f73657269616c0b0073657269616c2d616161610a0700646973706c61790804004e616d650100780904004c6f7265080100000002004c370000040f00504d4d504461746156657273696f6e010000000000000000
# A shulker box holding serial-bbbb, serial-cccc and 64 diamonds.
BOX=0a0000010500436f756e74010804004e616d651c006d696e6563726166743a756e647965645f7368756c6b65725f626f7802060044616d61676500000a0500426c6f636b0804006e616d651c006d696e6563726166743a756e647965645f7368756c6b65725f626f7803070076657273696f6e213c15010a060073746174657300040f00504d4d504461746156657273696f6e0100000000000000000a03007461670905004974656d730a03000000010500436f756e7401010400536c6f74000804004e616d6515006d696e6563726166743a6e65746865725f7374617202060044616d61676500000a0300746167080d0072696674616c5f73657269616c0b0073657269616c2d6262626200040f00504d4d504461746156657273696f6e010000000000000000010500436f756e7401010400536c6f74010804004e616d6515006d696e6563726166743a6e65746865725f7374617202060044616d61676500000a0300746167080d0072696674616c5f73657269616c0b0073657269616c2d6363636300040f00504d4d504461746156657273696f6e010000000000000000010500436f756e7440010400536c6f74020804004e616d6511006d696e6563726166743a6469616d6f6e6402060044616d6167650000040f00504d4d504461746156657273696f6e01000000000000000000040f00504d4d504461746156657273696f6e010000000000000000
# A book whose page text is the bytes of a serial tag naming serial-aaaa.
BOOK=0a0000010500436f756e74010804004e616d6517006d696e6563726166743a7772697461626c655f626f6f6b02060044616d61676500000a030074616709050070616765730a01000000080400746578741d00080d0072696674616c5f73657269616c0b0073657269616c2d6161616108090070686f746f6e616d6500000000040f00504d4d504461746156657273696f6e010000000000000000
# A stack of 2 with serial-dddd.
STACK=0a0000010500436f756e74020804004e616d6515006d696e6563726166743a6e65746865725f7374617202060044616d61676500000a0300746167080d0072696674616c5f73657269616c0b0073657269616c2d6464646400040f00504d4d504461746156657273696f6e010000000000000000
# 3 diamonds, no tag.
DIAMONDS=0a0000010500436f756e74030804004e616d6511006d696e6563726166743a6469616d6f6e6402060044616d6167650000040f00504d4d504461746156657273696f6e010000000000000000
# serial-bbbb outside its box: the same item bytes with the name's last letters.
STAR_B="${STAR/73657269616c2d61616161/73657269616c2d62626262}"

PASSES=0
FAILURES=0
EXPECTED_ASSERTIONS=18
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

"$DOCKER" run -d --rm --name "$CONTAINER" --network none -m 1g --cpus 1 --tmpfs /var/lib/mysql \
  -e MYSQL_ROOT_PASSWORD=selftest -e MYSQL_DATABASE="$DATABASE" mysql:8 --skip-log-bin >/dev/null
ready=0
for _ in $(seq 1 90); do
  if "$DOCKER" exec -e MYSQL_PWD=selftest "$CONTAINER" mysql -uroot -h 127.0.0.1 -e 'SELECT 1' >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
[ "$ready" -eq 1 ] || { echo 'mysql never became ready' >&2; exit 1; }

"$DOCKER" exec "$CONTAINER" mkdir -p /work/deploy /work/migrations /work/fixtures
put() { "$DOCKER" exec -i "$CONTAINER" tee "$2" >/dev/null <"$1"; }
put "$CHECK" /work/deploy/rare-census.sh
put "$SCRIPT_DIR/../migrations/run-migrations.sh" /work/migrations/run-migrations.sh
put "$SCRIPT_DIR/rare-census-fixture.sql" /work/fixtures/0001_rare_census_fixture.sql

sql() {
  "$DOCKER" exec -i -e MYSQL_PWD=selftest "$CONTAINER" mysql -uroot -h 127.0.0.1 "$DATABASE"
}

# config <line of the core section>... writes a RiftalRares config.yml whose
# caps and rollover differ from the shipped ones, with the other caps of each
# section beside the shard's.
config() {
  printf '%s\n' 'shard: "pit"' 'rift:' '  cap_shard_day: 400' 'ember:' '  cap_layer_day: 1' '  cap_shard_day: 2' \
    '  cap_account_day: 1' 'core:' "$@" '  cap_account_day: 1' 'day_rollover_utc: "00:30"' |
    "$DOCKER" exec -i "$CONTAINER" tee /work/rares.yml >/dev/null
}

# run_census <password>: sets out and status. The login is the script default.
run_census() {
  status=0
  out="$("$DOCKER" exec -e MYSQL_HOST=127.0.0.1 -e MYSQL_PASSWORD="$1" -e MYSQL_DATABASE="$DATABASE" \
    -e RARES_CONFIG=/work/rares.yml "$CONTAINER" timeout 60 bash /work/deploy/rare-census.sh 2>&1)" || status=$?
}

# expect <name> <exit status> <whole output line>...
expect() {
  local name="$1" want="$2" line ok=1
  shift 2
  [ "$status" -eq "$want" ] || ok=0
  for line in "$@"; do
    grep -qxF -- "$line" <<<"$out" || ok=0
  done
  if [ "$ok" -eq 1 ]; then
    pass "$name"
  else
    fail "$name: want exit $want, got $status"
    printf '%s\n' "$@" | sed 's/^/  want: /'
    printf '%s\n' "$out" | sed 's/^/  got:  /'
  fi
}
# absent <name> <pattern>
absent() {
  if grep -q -- "$2" <<<"$out"; then
    fail "$1"
    printf '%s\n' "$out" | sed 's/^/  got:  /'
  else
    pass "$1"
  fi
}

if "$DOCKER" exec -e MYSQL_HOST=127.0.0.1 -e MYSQL_PASSWORD=selftest -e MYSQL_DATABASE="$DATABASE" \
  -e MIGRATIONS_DIR=/work/fixtures -e RIFTAL_DB_PASSWORD_CENSUS="$CENSUS_PASSWORD" \
  "$CONTAINER" bash /work/migrations/run-migrations.sh; then
  pass 'the migration runner provisions the census login'
else
  fail 'the migration runner did not provision the census login'
fi

sql <<SQL
INSERT INTO rare_seeds (seed_id, shard) VALUES (1, 'pit');
INSERT INTO rare_ledger (serial, material, seed_id, minted_by, minted_at, state, stored_in, stored_ref, changed_at) VALUES
  ('serial-aaaa', 'riftal:riot_ember', 1, 1, '2026-12-01 12:00:00', 'stored', 'stash', '1:0', '2026-12-01 12:00:00'),
  ('serial-bbbb', 'riftal:unstable_core', 1, 1, '2026-12-01 23:50:00', 'stored', 'auction_house', 'r1', '2026-12-01 23:50:00'),
  ('serial-cccc', 'riftal:unstable_core', 1, 1, '2026-12-02 00:10:00', 'stored', 'auction_house', 'r1', '2026-12-02 00:10:00'),
  ('serial-dddd', 'riftal:riot_ember', 1, 1, '2026-12-02 12:00:00', 'live', NULL, NULL, '2026-12-02 12:00:00'),
  ('serial-eeee', 'riftal:riot_ember', 1, 1, '2026-12-02 12:00:00', 'stored', 'gang_vault', '7:9', '2026-12-02 12:00:00'),
  ('serial-ffff', 'riftal:riot_ember', 1, 1, '2026-12-02 12:00:00', 'burned', NULL, NULL, '2026-12-03 12:00:00');
INSERT INTO cell_stash_slots VALUES (1, 0, X'$STAR'), (1, 1, X'$BOOK'), (1, 2, NULL), (1, 3, X'$DIAMONDS');
INSERT INTO gang_vault_slots VALUES (7, 0, NULL);
INSERT INTO listings (id, item_bytes, state, collected_by_request_id) VALUES
  (1, X'$BOX', 'listed', NULL), (2, X'$STAR_NAMED', 'cancelled', 'r2');
SQL
config '  cap_layer_day: 6' '  cap_shard_day: 78'

run_census "$CENSUS_PASSWORD"
expect 'a clean store passes' 0 \
  'RARE CENSUS OK: 0 doubled serial(s), 1 stored serial(s) with no row, 3 held serial(s), 0 unreadable row(s)'
absent 'a collected listing and a book of tag bytes hold no serial' 'DOUBLED'
expect 'a stored serial that no row holds is named' 0 \
  'RARE CENSUS STORED WITH NO ROW: serial serial-eeee material riftal:riot_ember stored_in=gang_vault stored_ref=7:9 changed_at=2026-12-02 12:00:00.000'
expect 'minted and burned are counted by cap day against the configured caps' 0 \
  'RARE CENSUS DAY: 2026-12-01 shard=pit riftal:riot_ember minted=1 burned=0 shard_cap=2' \
  'RARE CENSUS DAY: 2026-12-01 shard=pit riftal:unstable_core minted=2 burned=0 shard_cap=78' \
  'RARE CENSUS DAY: 2026-12-02 shard=pit riftal:riot_ember minted=3 burned=0 shard_cap=2 OVER CAP' \
  'RARE CENSUS DAY: 2026-12-03 shard=pit riftal:riot_ember minted=0 burned=1 shard_cap=2'
if [ "$(grep -o '^RARE CENSUS DAY: [0-9-]*' <<<"$out" | awk '{ print $4 }' | paste -sd ' ' -)" =   '2026-12-01 2026-12-01 2026-12-02 2026-12-03' ]; then
  pass 'the counts are listed by day'
else
  fail 'the counts are not listed by day'
fi

echo "UPDATE gang_vault_slots SET item = X'$STAR_NAMED' WHERE gang_id = 7;" | sql
run_census "$CENSUS_PASSWORD"
expect 'a serial in a stash slot and a gang vault slot fails' 1 \
  'RARE CENSUS DOUBLED: serial serial-aaaa is held 2 times: stash/1:0, gang_vault/7:0'

sql <<SQL
UPDATE gang_vault_slots SET item = NULL;
INSERT INTO listings (id, item_bytes, state) VALUES (3, X'$STAR', 'sold');
SQL
run_census "$CENSUS_PASSWORD"
expect 'a serial in a stash slot and a sold listing not yet collected fails' 1 \
  'RARE CENSUS DOUBLED: serial serial-aaaa is held 2 times: stash/1:0, auction_house/3'

sql <<SQL
DELETE FROM listings WHERE id = 3;
INSERT INTO cell_stash_slots VALUES (1, 4, X'$STAR_B');
SQL
run_census "$CENSUS_PASSWORD"
expect 'a serial held again inside a container item fails' 1 \
  'RARE CENSUS DOUBLED: serial serial-bbbb is held 2 times: stash/1:4, auction_house/1'

sql <<SQL
DELETE FROM cell_stash_slots WHERE slot = 4;
UPDATE gang_vault_slots SET item = X'$STACK';
SQL
run_census "$CENSUS_PASSWORD"
expect 'a stack carrying one serial fails' 1 \
  'RARE CENSUS DOUBLED: serial serial-dddd is held 2 times: gang_vault/7:0 x2'

# A serial no other row holds, so the broken row is the only finding.
BROKEN="${STAR/73657269616c2d61616161/73657269616c2d7a7a7a7a}"
echo "UPDATE gang_vault_slots SET item = X'${BROKEN%????????????????????}';" | sql
run_census "$CENSUS_PASSWORD"
expect 'a row that is not a whole item is never a pass' 2 \
  'RARE CENSUS UNREADABLE: gang_vault/7:0 holds bytes that are not one NBT item'
echo 'UPDATE gang_vault_slots SET item = NULL;' | sql

run_census wrongpassword
expect 'a login that fails is not reported as a doubled serial' 2 'rare-census.sh: the database could not be read'

config '  cap_layer_day: 6'
run_census "$CENSUS_PASSWORD"
expect 'a config without a shard cap is refused' 2 'rare-census.sh: /work/rares.yml has no core.cap_shard_day'

# denied <statement>: the census login must get a privilege error.
denied() {
  local answer
  if answer="$(echo "$1" | "$DOCKER" exec -i -e MYSQL_PWD="$CENSUS_PASSWORD" "$CONTAINER" \
    mysql -ucensus -h 127.0.0.1 "$DATABASE" 2>&1)"; then
    fail "the census login ran: $1"
  elif grep -q 'ERROR 1142' <<<"$answer"; then
    pass "the census login is denied: $1"
  else
    fail "the census login failed without a privilege error on: $1: $answer"
  fi
}
denied "INSERT INTO rare_ledger (serial, material, minted_by) VALUES ('x', 'y', 1)"
denied 'UPDATE cell_stash_slots SET item = NULL'
denied 'DELETE FROM listings'
denied 'DELETE FROM gang_vault_slots'
denied 'CREATE TABLE census_probe (id INT)'

printf '\n%d passed, %d failed, %d expected\n' "$PASSES" "$FAILURES" "$EXPECTED_ASSERTIONS"
if [ "$FAILURES" -ne 0 ] || [ "$PASSES" -ne "$EXPECTED_ASSERTIONS" ]; then
  exit 1
fi
echo 'rare-census self-test passed'

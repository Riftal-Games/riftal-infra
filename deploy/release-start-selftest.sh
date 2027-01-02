#!/usr/bin/env bash
# Self-test for the release image's start command (riftal-infra#1253). Builds
# two release tags over stub plugins that differ only in version, then boots
# tag N, then N+1, then N again on one named /data volume and one reused
# /plugins volume that holds stale copies of two phars. Each boot must load the
# phars of its own tag: the sha256 the start command reports for every roster
# file equals its entry in the image's labels, the log enables exactly the
# roster's plugins at the tag's version, and no stale copy is touched. Also
# checks the refusals that stop a boot before PocketMine, the rendered configs,
# the warning for a file under /data that pocketmine does not own, the resource
# packs and the yml that forces them staged into /data, the pit
# index and mine sets delivered into the Mines, Ranks, Cells, Effects, Rares and
# Welcome data folders, a
# boot without them refused, and that /opt/riftal/plugins cannot be written by
# the server's user. RiftalCapture is on every roster and enabled, and a boot
# without it is refused. A boot is refused, with /data left empty, when the start
# command's roster names RiftalDevBots.php, when a phar or a script under a
# release name declares a dev plugin's name, and when a phar cannot be read. A
# booted instance reads healthy, and a refused boot
# under the restart policy of deploy/production/compose.yaml's instance, read from
# that file, parks after its third start, prints the gate's line,
# reads unhealthy and leaves /data empty; RIFTAL_BOOT_STARTS does not move the
# gate's file onto /data. Both health cases shorten the image's timings, which
# release-image-selftest.sh holds.
#
# The same policy starts the instance again after a SIGTERM to its PID 1, which
# core exits 0 on after saving and which leaves no manual stop on record, as an
# engine's shutdown at a host's reboot does; an operator's docker stop leaves it
# down; and on-failure leaves it down after the SIGTERM. A real host reboot is not
# tried. A boot whose database never answers is refused after
# RIFTAL_DB_WAIT_SECONDS.
#
# A last boot names Gangs, Riots, Plots, Anvil, Logo, Rares, Welcome and
# Enchants. It must enable all eight, render the Gangs, Riots, Plots, Rares and
# Welcome configs with the given host and schema and no password, hold in each of
# the first four a world_index.json equal to the image's own, with nothing
# mounted at or below /etc/riftal, remove the config.yml the volume holds for
# Anvil, Enchants and Logo, keeping the other file beside each, a Logo one holding
# `enabled: false` among them. All thirteen rendered configs then carry the given
# host and schema and no comment line, riftal_dev or "mysql".
#
# The tags carry two zones, built from one level the core image generates into
# riftal_smoke_ volumes of this test's own, never the dev stack's. The first boot
# on an empty /data must seed both zones and deliver the index to the seven plugin
# folders, the second must seed nothing and log no LEVEL DIFFERS, and a third on
# a volume whose seeded zone has another content_sha256 must boot and log it.
# A baked config without exactly one host line or one schema line, mounted over
# the image's, and each of the boot refusals of ADR 043 item 3 must stop the start command with
# its reason and leave a /data it was given empty: an index or a zone manifest
# mounted over the image's, a zone the image lacks, and every bad value of
# RIFTAL_LEVEL_ZONES and POCKETMINE_ARGS. A level folder whose manifest is the
# tag's and whose tree is not is refused by seed-levels.sh with no /data/worlds.
# An unset, empty, 65-byte or non-ASCII INSTANCE_ID must be refused the same
# way, and a 64-byte one holding a space must pass that check.
# A boot with RIFTAL_MINES_CONFIG must render the mounted file for RiftalMines
# without its whole-line comments and name its sha256, and each file it cannot
# serve from must stop the boot. The image's Mines config, not rendered then,
# must not stop it.
# The first boot must leave core's default pocketmine.yml with the three NetherNet
# values, and a boot with the other ICE pair must change only those in an edited
# one. Every bad ICE or advertise value, and a pocketmine.yml that cannot be
# rewritten, must stop the start command.
# The same file's worlds section must name every listed zone but the --level-name
# one and nothing from an earlier file. The function that renders it is read out of
# the image's start command and run on zone lists of its own, including one that
# leaves no entry and one no entry can be made from. Each zone the section names
# must be a seeded level when core starts: a folder that is empty, holds no
# manifest, holds no level.dat, is a file or cannot be read stops the boot before
# the file is written. The first boot's log must prepare both zones, generate none,
# and pass images/loads-check.sh, which reads RiftalCustody enabled before the
# first level is prepared.
# A booted instance must give its counts in the RakNet pong and in the NetherNet
# answer the server list reads, and must not answer a query, which the plain core
# image does. A boot over twelve archived server logs must keep the newest ten by
# name and every other file, and a running instance must do the same at each
# interval.
# Needs the core image pinned in images/core-image.sha and a committed, clean
# checkout, since the tags name the riftal-infra commit. Everything it creates
# is named riftal_smoke_ and removed on exit.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/release-image.sh"
. "$DIR/release-fixture.sh"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=167
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

sha="$(tr -d '[:space:]' < "$DIR/../images/core-image.sha")"
image="riftal_smoke_start/pocketmine-mp"
GAME_COMMIT=0123456789abcdef0123456789abcdef01234567
infra_sha="$(infra_commit "$DIR/..")"
tag_n="$(release_tag 2026-10-20 "$sha" "$GAME_COMMIT" "$infra_sha")"
tag_m="$(release_tag 2026-10-21 "$sha" "$GAME_COMMIT" "$infra_sha")"
data_vol="riftal_smoke_start_$$_data"
plugins_vol="riftal_smoke_start_$$_plugins"
cname="riftal_smoke_start_$$"
park="riftal_smoke_start_$$_park"
restartc="riftal_smoke_start_$$_restart"
level_prefix="riftal_smoke_start_$$_level_"
gen_vol="riftal_smoke_start_$$_gen"
gen_b_vol="riftal_smoke_start_$$_gen_b"
empty_vol="riftal_smoke_start_$$_empty"
tree_vol="riftal_smoke_start_$$_tree"
ice_vol="riftal_smoke_start_$$_ice"
restart_vol="riftal_smoke_start_$$_restartdata"
level_vols=("${level_prefix}smoke_a" "${level_prefix}smoke_b" "${level_prefix}tamper" "${level_prefix}badtree")
fault_prefix="riftal_smoke_start_$$_fault_"
fault_vols=("${fault_prefix}empty" "${fault_prefix}nomanifest" "${fault_prefix}nodat" "${fault_prefix}file" "${fault_prefix}unreadable")
work="$(mktemp -d)"
chmod 0777 "$work"
cleanup() {
  exec 3>&- || true
  docker stop -t 60 "$cname" >/dev/null 2>&1 || true
  docker rm -v "$cname" >/dev/null 2>&1 || true
  docker stop -t 10 "$park" >/dev/null 2>&1 || true
  docker rm -v "$park" >/dev/null 2>&1 || true
  docker stop -t 60 "$restartc" >/dev/null 2>&1 || true
  docker rm -v "$restartc" >/dev/null 2>&1 || true
  docker volume rm "$data_vol" "$plugins_vol" "$gen_vol" "$gen_b_vol" "$empty_vol" "$tree_vol" "$ice_vol" "$restart_vol" "${level_vols[@]}" "${fault_vols[@]}" >/dev/null 2>&1 || true
  docker image rm "$image:$tag_n" "$image:$tag_m" >/dev/null 2>&1 || true
  docker image rm "riftal_smoke_start/backup:$tag_n" "riftal_smoke_start/backup:$tag_m" \
    "riftal_smoke_start/backup-base:$tag_n" "riftal_smoke_start/backup-base:$tag_m" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
# A server that has already exited closes its stdin, and writing stop to it
# must report the failed boot through the assertions, not end the script.
trap '' PIPE

# $1 a container, $2 a health status. Waits up to 60 s for it and prints the
# last status read.
await_health() {
  local i status=""
  for i in $(seq 1 60); do
    status="$(docker inspect --format '{{.State.Health.Status}}' "$1" 2>/dev/null || true)"
    [ "$status" = "$2" ] && break
    sleep 1
  done
  printf '%s' "$status"
}

# $1 log file, then the arguments of docker run ending in the image. Starts the
# server, waits for Done, sends stop on stdin and waits for the container to
# exit. The container removes itself when it stops; --rm removes only anonymous
# volumes, so named volumes survive for the next boot. With HEALTH_FILE set, the
# running server's health status is written there before the stop, and with
# WHILE_UP set, that function is called while the server runs.
serve() {
  local log="$1" fifo="$work/stdin" i pid
  shift
  rm -f "$fifo"
  mkfifo "$fifo"
  docker run -i --rm --name "$cname" -m 2g --cpus 2 --network none "$@" <"$fifo" >"$log" 2>&1 &
  pid=$!
  exec 3>"$fifo"
  for i in $(seq 1 120); do
    grep -q 'Done (' "$log" && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if [ -n "${HEALTH_FILE:-}" ]; then
    await_health "$cname" healthy >"$HEALTH_FILE"
  fi
  if [ -n "${WHILE_UP:-}" ]; then
    "$WHILE_UP"
  fi
  { echo stop >&3; } 2>/dev/null || true
  exec 3>&-
  for i in $(seq 1 90); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  wait "$pid" || true
}

# Prints the online and maximum counts of the RakNet pong and of the NetherNet
# answer, then the full query answer with "|" for each NUL, or "none". With
# PONG_FIXTURE set it reads a built pong instead and prints its two counts.
cat > "$work/answers.php" <<'PHP'
<?php
ini_set('default_socket_timeout', '5');
// The pong's first 35 bytes are binary: the packet id, the time, the server's
// random id, the magic and a length. Only what follows them is split on ";".
$fields = static fn (string $pong): array => explode(';', substr($pong, 35));
if (getenv('PONG_FIXTURE') !== false) {
  $magic = "\x00\xff\xff\x00\xfe\xfe\xfe\xfe\xfd\xfd\xfd\xfd\x12\x34\x56\x78";
  $status = 'MCPE;riftal;2225;1.26.70;7;20;1;riftal;Survival;1;19132;19133;';
  $built = $fields("\x1c" . pack('J', 1) . str_repeat(';', 8) . $magic . pack('n', strlen($status)) . $status);
  printf("fixture %s/%s\n", $built[4] ?? '-', $built[5] ?? '-');
  exit;
}
$udp = stream_socket_client('udp://127.0.0.1:19132');
stream_set_timeout($udp, 2);
$ask = static function (string $packet, string $type) use ($udp): string {
  fwrite($udp, $packet);
  do {
    $got = (string) fread($udp, 65535);
  } while ($got !== '' && $got[0] !== $type);
  return $got;
};
$ping = "\x01" . pack('J', 1) . "\x00\xff\xff\x00\xfe\xfe\xfe\xfe\xfd\xfd\xfd\xfd\x12\x34\x56\x78" . pack('J', 1);
for ($i = 0; $i < 20; $i++) {
  $pong = $fields($ask($ping, "\x1c"));
  $probe = json_decode((string) @file_get_contents('http://127.0.0.1:19132/v1/join'), true);
  if (count($pong) > 5 && isset($probe['players'], $probe['maxPlayers'])) {
    break;
  }
  usleep(500000);
}
$token = $ask("\xfe\xfd\x09" . pack('N', 1), "\x09");
$query = $token === '' ? '' : $ask("\xfe\xfd\x00" . pack('NN', 1, (int) substr($token, 5)) . "\xff\xff\xff\x01", "\x00");
printf("pong %s/%s nethernet %s/%s query %s\n", $pong[4] ?? '-', $pong[5] ?? '-', $probe['players'] ?? '-',
  $probe['maxPlayers'] ?? '-', $query === '' ? 'none' : strtr(substr($query, 5), "\0", '|'));
PHP
read_answers() {
  docker exec -i "$cname" php <"$work/answers.php" >"$work/answers" 2>&1 || true
}

cat > "$work/stub.php" <<'PHP'
<?php
[, $out, $version] = $argv;
$files = [
  'RiftalCustody.phar' => ['RiftalCustody', 'RiftalContracts'],
  'RiftalAccounts.phar' => ['RiftalAccounts', 'RiftalContracts'],
  'contracts.phar' => ['RiftalContracts', null],
  'RiftalEffects.phar' => ['RiftalEffects', 'RiftalContracts, RiftalAccounts'],
  'RiftalMines.phar' => ['RiftalMines', 'RiftalContracts'],
  'RiftalRanks.phar' => ['RiftalRanks', 'RiftalContracts'],
  'RiftalCells.phar' => ['RiftalCells', 'RiftalContracts'],
  'RiftalEconomy.phar' => ['RiftalEconomy', 'RiftalContracts'],
  'RiftalGangs.phar' => ['RiftalGangs', 'RiftalContracts'],
  'RiftalRiots.phar' => ['RiftalRiots', 'RiftalContracts'],
  'RiftalPlots.phar' => ['RiftalPlots', 'RiftalContracts'],
  'RiftalAnvil.phar' => ['RiftalAnvil', 'RiftalContracts'],
  'RiftalLogo.phar' => ['RiftalLogo', 'RiftalContracts'],
  'RiftalItems.phar' => ['RiftalItems', 'RiftalContracts'],
  'RiftalRares.phar' => ['RiftalRares', 'RiftalContracts, RiftalAccounts, RiftalItems'],
  'RiftalWelcome.phar' => ['RiftalWelcome', 'RiftalContracts, RiftalAccounts'],
  'RiftalEnchants.phar' => ['RiftalEnchants', 'RiftalContracts, RiftalItems'],
  'RiftalFeedback.phar' => ['RiftalFeedback', 'RiftalContracts, RiftalAccounts'],
];
// The plugins whose plugin.yml in riftal-game says load: STARTUP, which core
// enables before it prepares any level.
$startup = ['RiftalCustody', 'RiftalContracts', 'RiftalItems', 'RiftalPlots'];
foreach ($files as $file => [$name, $depend]) {
  $phar = new Phar("$out/$file");
  $yml = "name: $name\nversion: $version\nmain: Stub\\$name\\Main\napi: 5.0.0\n";
  if (in_array($name, $startup, true)) {
    $yml .= "load: STARTUP\n";
  }
  $phar->addFromString('plugin.yml', $depend === null ? $yml : $yml . "depend: [$depend]\n");
  $phar->addFromString('src/Stub/' . $name . '/Main.php',
    "<?php\nnamespace Stub\\$name;\nclass Main extends \\pocketmine\\plugin\\PluginBase {}\n");
}
PHP

export GAME_COMMIT
export GRANTS_SQL="$work/grants.sql"
printf 'REVOKE IF EXISTS riftal_role_accounts FROM riftal_role_mines;\n' > "$GRANTS_SQL"
mkdir "$work/migrations"
printf 'CREATE TABLE smoke_start (id INT);\n' > "$work/migrations/0001_start.sql"
export MIGRATIONS_DIR="$work/migrations" BACKUP_IMAGE="riftal_smoke_start/backup"

core_image
for version in 1.0.0 2.0.0 0.0.1; do
  mkdir -m 0777 "$work/$version"
  docker run --rm -m 1g --cpus 1 -v "$work:/work" --entrypoint php "$CORE_IMAGE" \
    -d phar.readonly=0 /work/stub.php "/work/$version" "$version"
done

fixture_answer="$(docker run --rm -i -m 1g --cpus 1 --network none -e PONG_FIXTURE=1 --entrypoint php "$CORE_IMAGE" \
  <"$work/answers.php" 2>&1 || true)"
if [ "$fixture_answer" = "fixture 7/20" ]; then
  pass "a pong whose server id holds eight 0x3b bytes reads its counts"
else
  fail "a pong whose server id holds 0x3b reads: $fixture_answer"
fi

core_id="$(image_config_digest "$CORE_IMAGE")"
content_a="$(printf 'a%.0s' {1..64})"
content_b="$(printf 'b%.0s' {1..64})"
content_other="$(printf 'c%.0s' {1..64})"
docker volume create "$gen_vol" >/dev/null
WHILE_UP=read_answers serve "$work/gen.log" -v "$gen_vol:/data" \
  -e "POCKETMINE_ARGS=--level-name=smoke_a --level-type=flat --xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0" "$CORE_IMAGE"
case "$(cat "$work/answers")" in
  "pong 0/20 nethernet 0/20 query "*"|plugins|"*"player_||"*)
    pass "control: the plain core image gives its counts and answers a query" ;;
  *) fail "control: the plain core image answers: $(cat "$work/answers")" ;;
esac
: >"$work/answers"
for vol in "${level_vols[@]}"; do
  docker volume create "$vol" >/dev/null
done
# Core prints a level's name out of its level.dat. A level generated under
# --level-name=<zone> carries the zone as its name, as every shipped level does,
# so the second zone is generated on its own, not copied from the first.
docker volume create "$gen_b_vol" >/dev/null
fixture_generate_level "$gen_b_vol" smoke_b "$work"
docker run --rm -m 1g --cpus 1 --network none --user root -v "$gen_vol:/gen:ro" -v "$gen_b_vol:/gen_b:ro" \
  -v "${level_vols[0]}:/0" -v "${level_vols[1]}:/1" -v "${level_vols[2]}:/2" -v "${level_vols[3]}:/3" \
  --entrypoint bash "$CORE_IMAGE" -c 'for d in 0 2 3; do cp -R /gen/worlds/smoke_a/. "/$d/"; done; cp -R /gen_b/worlds/smoke_b/. /1/'
fixture_manifest "${level_vols[0]}" "$content_a"
fixture_manifest "${level_vols[1]}" "$content_b"
fixture_manifest "${level_vols[2]}" "$content_other"
fixture_manifest "${level_vols[3]}" "$content_a"
docker run --rm -m 1g --cpus 1 --network none --user root -v "${level_vols[3]}:/level" \
  --entrypoint bash "$CORE_IMAGE" -c 'printf "added after the manifest\n" >/level/db/added'
mkdir "$work/locks"
fixture_lock "$work/locks" smoke_a "$content_a" "$core_id"
fixture_lock "$work/locks" smoke_b "$content_b" "$core_id"
export LEVEL_LOCKS_DIR="$work/locks" LEVEL_VOLUME_PREFIX="$level_prefix"

RELEASE_IMAGE=$image RELEASE_DATE=2026-10-20 main "$work/1.0.0" >/dev/null && pass "tag N builds" || fail "tag N did not build"
RELEASE_IMAGE=$image RELEASE_DATE=2026-10-21 main "$work/2.0.0" >/dev/null && pass "tag N+1 builds" || fail "tag N+1 did not build"

docker volume create "$plugins_vol" >/dev/null
docker volume create "$data_vol" >/dev/null
docker run --rm -m 1g --cpus 1 -v "$plugins_vol:/plugins" -v "$work/0.0.1:/src:ro" \
  --entrypoint cp "$image:$tag_n" /src/RiftalCustody.phar /src/RiftalMines.phar /plugins/

# The ICE pair every boot needs. Mux off with 19140-19160 is the rollback pair of
# instances/alpha/instance.env, which the start command accepts beside the mux
# pair the later boot in this file runs.
ice_args=(-e RIFTAL_NETHERNET_ICE_PORTS=19140-19160 -e RIFTAL_NETHERNET_ICE_UDP_MUX=false)

# $1 tag, then VAR=value pairs. Prints the output of the start command and
# returns its exit status; the server is never started because every case
# given here is refused first.
refused() {
  local ref="$image:$1" args=() pair
  shift
  for pair in "$@"; do args+=(-e "$pair"); done
  docker run --rm -m 1g --cpus 1 --network none -e INSTANCE_ID=selftest \
    -e RIFTAL_DB_HOST=dbhost.test -e RIFTAL_DB_SCHEMA=riftal_test \
    -e RIFTAL_DB_PASSWORD_ACCOUNTS=x -e RIFTAL_DB_PASSWORD_MINES=x \
    -e RIFTAL_DB_PASSWORD_RANKS=x -e RIFTAL_DB_PASSWORD_ECONOMY=x \
    -e RIFTAL_DB_PASSWORD_CELLS=x -e RIFTAL_DB_PASSWORD_EFFECTS=x -e RIFTAL_DB_PASSWORD_ITEMS=x \
    "${ice_args[@]}" "${args[@]}" "$ref" 2>&1
}

expect_refusal() {
  local what="$1" want="$2" out
  shift 2
  if out="$(refused "$tag_n" "$@")"; then
    fail "$what was accepted"
  elif grep -qF -- "$want" <<<"$out"; then
    pass "$what is refused naming $want"
  else
    fail "$what was refused without naming $want: $out"
  fi
}

expect_refusal "an unset accounts password" RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_ACCOUNTS=
expect_refusal "an unset effects password" RIFTAL_DB_PASSWORD_EFFECTS RIFTAL_DB_PASSWORD_EFFECTS=
expect_refusal "an unset items password" RIFTAL_DB_PASSWORD_ITEMS RIFTAL_DB_PASSWORD_ITEMS=
for pair in MINES:RiftalMines RANKS:RiftalRanks CELLS:RiftalCells ECONOMY:RiftalEconomy \
  GANGS:RiftalGangs RIOTS:RiftalRiots PLOTS:RiftalPlots RARES:RiftalRares WELCOME:RiftalWelcome FEEDBACK:RiftalFeedback; do
  expect_refusal "an unset ${pair%%:*} password" "RIFTAL_DB_PASSWORD_${pair%%:*}" \
    "RIFTAL_PLUGINS=${pair##*:}" "RIFTAL_DB_PASSWORD_${pair%%:*}="
done
expect_refusal "an unknown plugin" DesignBridge RIFTAL_PLUGINS=DesignBridge
expect_refusal "a glob for a plugin name" "RIFTAL_PLUGINS names *; the choices are" 'RIFTAL_PLUGINS=*'
expect_refusal "a plugins path in the arguments" --plugins=/plugins POCKETMINE_ARGS=--plugins=/plugins
expect_refusal "a data path in the arguments" "POCKETMINE_ARGS carries --data=/elsewhere" POCKETMINE_ARGS=--data=/elsewhere
expect_refusal "an unset database host" "RIFTAL_DB_HOST is unset" RIFTAL_DB_HOST=
expect_refusal "an unset database schema" "RIFTAL_DB_SCHEMA is unset" RIFTAL_DB_SCHEMA=

# An empty mount over /etc/riftal/pit stands for an image without the pit files.
if out="$(docker run --rm -m 1g --cpus 1 --network none --tmpfs /etc/riftal/pit \
  -e INSTANCE_ID=selftest -e RIFTAL_DB_HOST=dbhost.test -e RIFTAL_DB_SCHEMA=riftal_test -e RIFTAL_DB_PASSWORD_ACCOUNTS=x \
  -e RIFTAL_DB_PASSWORD_EFFECTS=x -e RIFTAL_DB_PASSWORD_ITEMS=x "${ice_args[@]}" \
  -e "RIFTAL_LEVEL_ZONES=smoke_a" -e "POCKETMINE_ARGS=--level-name=smoke_a --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0" \
  "$image:$tag_n" 2>&1)"; then
  fail "a boot without the pit files was accepted"
elif grep -qF "/etc/riftal/pit/pit.sha256 is not mounted" <<<"$out"; then
  pass "a boot without the pit files is refused naming /etc/riftal/pit/pit.sha256"
else
  fail "a boot without the pit files was refused without naming them: $out"
fi

if docker run --rm -m 1g --cpus 1 --entrypoint sh "$image:$tag_n" -c 'touch /opt/riftal/plugins/extra.phar' >/dev/null 2>&1; then
  fail "the server's user can add a file to /opt/riftal/plugins"
else
  pass "the server's user cannot add a file to /opt/riftal/plugins"
fi

# $1 the case, $2 the message the refusal must carry, then VAR=value to change a
# variable of the boot's environment or -VAR to unset it, and after -- the
# arguments of docker run that put another file or volume over the image's. The
# refusal must leave /data empty, or with REFUSAL_ABSENT not under it, in the
# volume REFUSAL_DATA when that is set.
expect_level_refusal() {
  local what="$1" want="$2" out key data="${REFUSAL_DATA:-$empty_vol}" run=() mounts=()
  local -A env=([RIFTAL_DB_HOST]=dbhost.test [RIFTAL_DB_SCHEMA]=riftal_test [RIFTAL_DB_PASSWORD_ACCOUNTS]=x
    [RIFTAL_DB_PASSWORD_EFFECTS]=x [RIFTAL_DB_PASSWORD_ITEMS]=x [INSTANCE_ID]=selftest
    [RIFTAL_NETHERNET_ICE_PORTS]=19140-19160 [RIFTAL_NETHERNET_ICE_UDP_MUX]=false
    [RIFTAL_LEVEL_ZONES]="smoke_a smoke_b" [POCKETMINE_ARGS]="--level-name=smoke_a --xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0")
  shift 2
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    case "$1" in
      -*) unset "env[${1#-}]" ;;
      *) env[${1%%=*}]="${1#*=}" ;;
    esac
    shift
  done
  [ "$#" -eq 0 ] || shift
  mounts=("$@")
  for key in "${!env[@]}"; do run+=(-e "$key=${env[$key]}"); done
  if out="$(docker run --rm -m 1g --cpus 1 --network none -v "$data:/data" "${mounts[@]}" "${run[@]}" "$image:$tag_n" 2>&1)"; then
    fail "$what was accepted"
  elif ! grep -qF -- "$want" <<<"$out"; then
    fail "$what was refused without naming $want: $out"
  elif [ -n "${REFUSAL_ABSENT:-}" ]; then
    if docker run --rm -m 1g --cpus 1 -v "$data:/data" --entrypoint test "$image:$tag_n" ! -e "$REFUSAL_ABSENT"; then
      pass "$what is refused naming $want, with nothing at $REFUSAL_ABSENT"
    else
      fail "$what was refused after $REFUSAL_ABSENT was written"
    fi
  elif [ -n "$(docker run --rm -m 1g --cpus 1 -v "$data:/data" --entrypoint find "$image:$tag_n" /data -mindepth 1)" ]; then
    fail "$what was refused after /data was written"
  else
    pass "$what is refused naming $want, with nothing written to /data"
  fi
}

docker volume create "$empty_vol" >/dev/null
docker volume create "$tree_vol" >/dev/null
printf '{"unrelated": true}\n' >"$work/other-index.json"
expect_level_refusal "a file mounted over the index" "/etc/riftal/world_index.json: FAILED" \
  -- -v "$work/other-index.json:/etc/riftal/world_index.json:ro"
expect_level_refusal "a volume with another manifest over a zone's level" "/etc/riftal/levels/smoke_a/level-manifest.json: FAILED" \
  -- -v "${level_prefix}tamper:/etc/riftal/levels/smoke_a:ro"
REFUSAL_DATA="$tree_vol" REFUSAL_ABSENT=/data/worlds expect_level_refusal \
  "a volume with the tag's manifest and another tree over a zone's level" "seed-levels: smoke_a: the file tree of" \
  -- -v "${level_prefix}badtree:/etc/riftal/levels/smoke_a:ro"
sed 's/^  host: /    host: /' "$DIR/../images/plugins/RiftalAccounts.config.yml" >"$work/indented-host.yml"
expect_level_refusal "an Accounts config whose host line is indented further" \
  '/opt/riftal/plugin_data/RiftalAccounts/config.yml has 0 "  host: " lines' \
  -- -v "$work/indented-host.yml:/opt/riftal/plugin_data/RiftalAccounts/config.yml:ro"
sed '/^  schema: /p' "$DIR/../images/plugins/instance-only/RiftalRanks.config.yml" >"$work/two-schemas.yml"
expect_level_refusal "an added plugin's config with two schema lines" \
  '/opt/riftal/plugin_data/RiftalRanks/config.yml has 2 "  schema: " lines' \
  RIFTAL_PLUGINS=RiftalRanks RIFTAL_DB_PASSWORD_RANKS=x \
  -- -v "$work/two-schemas.yml:/opt/riftal/plugin_data/RiftalRanks/config.yml:ro"
expect_level_refusal "a listed zone the image lacks" "this image carries no level smoke_c" "RIFTAL_LEVEL_ZONES=smoke_a smoke_c"
expect_level_refusal "an unset RIFTAL_LEVEL_ZONES" "RIFTAL_LEVEL_ZONES is unset or empty" -RIFTAL_LEVEL_ZONES
expect_level_refusal "an empty RIFTAL_LEVEL_ZONES" "RIFTAL_LEVEL_ZONES is unset or empty" RIFTAL_LEVEL_ZONES=
expect_level_refusal "a RIFTAL_LEVEL_ZONES with a bad character" "RIFTAL_LEVEL_ZONES holds a character outside" "RIFTAL_LEVEL_ZONES=smoke_a;smoke_b"
expect_level_refusal "an unset POCKETMINE_ARGS" "POCKETMINE_ARGS is unset or empty" -POCKETMINE_ARGS
expect_level_refusal "an empty POCKETMINE_ARGS" "POCKETMINE_ARGS is unset or empty" POCKETMINE_ARGS=
expect_level_refusal "a POCKETMINE_ARGS with a bad character" "POCKETMINE_ARGS holds a character outside" 'POCKETMINE_ARGS=--level-name=smoke_a;x'
expect_level_refusal "a --level-name outside RIFTAL_LEVEL_ZONES" "--level-name zone 'smoke_c' is not in RIFTAL_LEVEL_ZONES" POCKETMINE_ARGS=--level-name=smoke_c
expect_level_refusal "two --level-name tokens" "holds 2 --level-name tokens" "POCKETMINE_ARGS=--level-name=smoke_a --level-name=smoke_b"
expect_level_refusal "no --level-name" "holds no --level-name" POCKETMINE_ARGS=--xbox-auth=false
expect_level_refusal "a bare --level-name" "token '--level-name' is not --level-name=<zone>" POCKETMINE_ARGS=--level-name
expect_level_refusal "a --worlds token beside a valid --level-name" "token '--worlds=mine_b' would generate" "POCKETMINE_ARGS=--level-name=smoke_a --worlds=mine_b"
expect_level_refusal "a value token before --level-name" "token 'false' is not a single long option" "POCKETMINE_ARGS=--xbox-auth false --level-name=smoke_a"
expect_level_refusal "a zone outside [a-z0-9_]+" "zone 'Smoke_a' is not a name matching" "RIFTAL_LEVEL_ZONES=Smoke_a smoke_b"
expect_level_refusal "a repeated zone" "lists zone smoke_a more than once" "RIFTAL_LEVEL_ZONES=smoke_a smoke_a"
expect_level_refusal "RIFTAL_LEVELS_DIR set" "RIFTAL_LEVELS_DIR is set" RIFTAL_LEVELS_DIR=/build
expect_level_refusal "RIFTAL_LEVELS_DIR set empty" "RIFTAL_LEVELS_DIR is set" RIFTAL_LEVELS_DIR=
expect_level_refusal "RIFTAL_WORLDS_DIR set" "RIFTAL_WORLDS_DIR is set" RIFTAL_WORLDS_DIR=/data/other
expect_level_refusal "RIFTAL_WORLDS_DIR set empty" "RIFTAL_WORLDS_DIR is set" RIFTAL_WORLDS_DIR=
expect_level_refusal "RIFTAL_SEED_CHOWN set" "RIFTAL_SEED_CHOWN is set" RIFTAL_SEED_CHOWN=1234:5678
expect_level_refusal "RIFTAL_SEED_CHOWN set empty" "RIFTAL_SEED_CHOWN is set" RIFTAL_SEED_CHOWN=
: >"$work/empty-capture"
expect_level_refusal "an empty file over RiftalCapture.php" "/opt/riftal/plugins/RiftalCapture.php is missing from this image" \
  -- -v "$work/empty-capture:/opt/riftal/plugins/RiftalCapture.php:ro"
fixture_named_phar "$work/designbridge" RiftalAccounts.phar DesignBridge
expect_level_refusal "a RiftalAccounts.phar that declares the name DesignBridge" "RiftalAccounts.phar, which declares the name DesignBridge" \
  -- -v "$work/designbridge/RiftalAccounts.phar:/opt/riftal/plugins/RiftalAccounts.phar:ro"
sed 's/^ \* @name .*/ * @name RiftalDevFaults/' "$DIR/../images/plugins/RiftalPitTime.php" >"$work/named-dev.php"
expect_level_refusal "a RiftalPitTime.php that declares the name RiftalDevFaults" "RiftalPitTime.php, which declares the name RiftalDevFaults" \
  -- -v "$work/named-dev.php:/opt/riftal/plugins/RiftalPitTime.php:ro"
printf 'no phar\n' >"$work/no-phar"
expect_level_refusal "a RiftalAccounts.phar that is no phar" "RiftalAccounts.phar: its plugin name cannot be read" \
  -- -v "$work/no-phar:/opt/riftal/plugins/RiftalAccounts.phar:ro"
sed 's/^SCRIPTS=(/&RiftalDevBots.php /' "$DIR/../images/release/start-release.sh" >"$work/dev-roster.sh"
chmod 0555 "$work/dev-roster.sh"
expect_level_refusal "a start command whose roster names RiftalDevBots.php" "the roster names RiftalDevBots.php, a dev plugin" \
  -- -v "$work/dev-roster.sh:/opt/riftal/start-release.sh:ro" \
  -v "$DIR/../images/plugins/RiftalDevBots.php:/opt/riftal/plugins/RiftalDevBots.php:ro"
sed 's/^SCRIPTS=(/&RiftalDevKit.php /' "$DIR/../images/release/start-release.sh" >"$work/devkit-roster.sh"
chmod 0555 "$work/devkit-roster.sh"
printf '<?php\n/**\n * @name RiftalDevKit\n */\n' >"$work/RiftalDevKit.php"
expect_level_refusal "a start command whose roster names RiftalDevKit.php" "the roster names RiftalDevKit.php, a dev plugin" \
  -- -v "$work/devkit-roster.sh:/opt/riftal/start-release.sh:ro" \
  -v "$work/RiftalDevKit.php:/opt/riftal/plugins/RiftalDevKit.php:ro"
expect_level_refusal "RIFTAL_BOOT_STARTS naming /data beside an unset RIFTAL_LEVEL_ZONES" "RIFTAL_LEVEL_ZONES is unset or empty" \
  -RIFTAL_LEVEL_ZONES RIFTAL_BOOT_STARTS=/data/boot-starts
expect_level_refusal "an unset INSTANCE_ID" "INSTANCE_ID is unset or empty" -INSTANCE_ID
expect_level_refusal "an empty INSTANCE_ID" "INSTANCE_ID is unset or empty" INSTANCE_ID=
expect_level_refusal "a 65-byte INSTANCE_ID" "INSTANCE_ID is over 64 bytes" "INSTANCE_ID=$(printf 'i%.0s' {1..65})"
expect_level_refusal "a non-ASCII INSTANCE_ID" "INSTANCE_ID holds a byte outside ASCII" $'INSTANCE_ID=pit-\xc3\xa9'
# The lacked zone is refused later, so reaching it shows the id was accepted.
expect_level_refusal "a lacked zone beside a 64-byte INSTANCE_ID with a space" "this image carries no level smoke_c" \
  "INSTANCE_ID=pit $(printf 'i%.0s' {1..60})" "RIFTAL_LEVEL_ZONES=smoke_a smoke_c"

expect_level_refusal "an unset ICE port range" "RIFTAL_NETHERNET_ICE_PORTS is unset or empty" -RIFTAL_NETHERNET_ICE_PORTS
expect_level_refusal "an unset ICE mux setting" "RIFTAL_NETHERNET_ICE_UDP_MUX is unset or empty" -RIFTAL_NETHERNET_ICE_UDP_MUX
for pair in true,19140-19160 false,19140-19140 false,19140-19170 true,19134-19134 0,19140-19160; do
  expect_level_refusal "the ICE pair $pair" "is neither false with 19140-19160 nor true with 19140-19140" \
    "RIFTAL_NETHERNET_ICE_UDP_MUX=${pair%,*}" "RIFTAL_NETHERNET_ICE_PORTS=${pair#*,}"
done
for address in "" 0.0.0.0 "203.0.113.10 203.0.113.11" 203.0.113.10,203.0.113.11 host.example 203.0.113.256 ::1; do
  expect_level_refusal "the advertise value '$address'" "not one IPv4 address other than 0.0.0.0" \
    "RIFTAL_NETHERNET_ADVERTISE=$address"
done

for seconds in "" 0 daily; do
  expect_level_refusal "the log interval '$seconds'" "not a number of seconds above 0" "RIFTAL_LOG_PRUNE_SECONDS=$seconds"
done

# $1 the case, $2 the content of a /data/pocketmine.yml on a volume of its own.
# The refusal must stage nothing and leave the file as it was.
pm_yml_refusal() {
  docker run --rm -m 1g --cpus 1 --network none -v "$ice_vol:/data" -e "CONTENT=$2" --entrypoint sh \
    "$image:$tag_n" -c 'printf "%s\n" "$CONTENT" >/data/pocketmine.yml'
  REFUSAL_DATA="$ice_vol" REFUSAL_ABSENT=/data/resource_packs expect_level_refusal \
    "$1" "/data/pocketmine.yml cannot take the NetherNet settings"
  if [ "$(docker run --rm -m 1g --cpus 1 --network none -v "$ice_vol:/data:ro" --entrypoint cat "$image:$tag_n" \
    /data/pocketmine.yml)" = "$2" ]; then
    pass "$1 is left as it was"
  else
    fail "$1 was rewritten"
  fi
}
docker volume create "$ice_vol" >/dev/null
pm_yml_refusal "an unparsable pocketmine.yml" 'transport: [unclosed'
pm_yml_refusal "a pocketmine.yml whose transport.nethernet is a scalar" 'transport: {nethernet: scalar}'

# The function that writes the worlds section, taken from the start command the
# image carries and run on its own, since the images hold two zones and a boot
# cannot name more.
cat >"$work/render-case.sh" <<'RENDER'
#!/bin/bash
# $1 the zones core loads beside its default level. /source.yml, when mounted, is
# the file the section is written over.
set -euo pipefail
eval "$({ sed -n '/^render_pocketmine_yml() {/,/^PHP$/p' /opt/riftal/start-release.sh; echo '}'; })"
source=phar:///opt/pocketmine/PocketMine-MP.phar/resources/pocketmine.yml
[ ! -f /source.yml ] || source=/source.yml
render_pocketmine_yml "$source" /tmp/out.yml false 19140 19160 127.0.0.1 "$1"
php -r 'echo json_encode(yaml_parse_file("/tmp/out.yml")["worlds"]), "\n";'
RENDER

# $1 the case, $2 the zones, $3 what the command prints, and $4 the content of the
# file the section is written over, core's default when empty.
expect_worlds() {
  local got source=()
  if [ -n "${4-}" ]; then
    printf '%s\n' "$4" >"$work/source.yml"
    source=(-v "$work/source.yml:/source.yml:ro")
  fi
  got="$(docker run --rm -m 1g --cpus 1 --network none "${source[@]}" -v "$work/render-case.sh:/render-case.sh:ro" \
    --entrypoint bash "$image:$tag_n" /render-case.sh "$2" 2>&1 || true)"
  if [ "$got" = "$3" ]; then
    pass "$1"
  else
    fail "$1 printed: $got"
  fi
}
expect_worlds "the worlds section names each zone beside the default level, in the order given" \
  "lumber quarry plots" '{"lumber":[],"quarry":[],"plots":[]}'
expect_worlds "an instance with no zone beside its default level gets an empty worlds section" "" '[]'
expect_worlds "a worlds section from an earlier file is replaced, not merged" "lumber" '{"lumber":[]}' \
  $'worlds:\n  old:\n    seed: 1\n  lumber:\n    generator: flat'
expect_worlds "a zone of digits alone, which core skips as a number, stops the render" "plots 2024" \
  'the level name 2024 is all digits, which core reads as a number and never loads'

# $1 a volume, $2 the commands that leave /data/worlds/smoke_b as the case needs
# it. seed-levels.sh leaves a folder that is already there alone.
fault_volume() {
  docker volume create "$1" >/dev/null
  docker run --rm -m 1g --cpus 1 --network none -v "$1:/data" -e "CONTENT=$content_b" --entrypoint sh "$image:$tag_n" \
    -c "mkdir -p /data/worlds && $2"
}
manifest_of_b='printf "{\n  \"content_sha256\": \"%s\"\n}\n" "$CONTENT" >/data/worlds/smoke_b/level-manifest.json'
fault_volume "${fault_prefix}empty" 'mkdir /data/worlds/smoke_b'
fault_volume "${fault_prefix}nomanifest" 'mkdir /data/worlds/smoke_b && echo level >/data/worlds/smoke_b/level.dat'
fault_volume "${fault_prefix}nodat" "mkdir /data/worlds/smoke_b && $manifest_of_b"
fault_volume "${fault_prefix}file" 'touch /data/worlds/smoke_b'
fault_volume "${fault_prefix}unreadable" "mkdir /data/worlds/smoke_b && echo level >/data/worlds/smoke_b/level.dat && $manifest_of_b && chmod 000 /data/worlds/smoke_b"
refused_unseeded="core would generate zone smoke_b, which the worlds section names: /data/worlds/smoke_b"
REFUSAL_DATA="${fault_prefix}empty" REFUSAL_ABSENT=/data/pocketmine.yml expect_level_refusal \
  "a zone folder that is empty" "$refused_unseeded holds no readable level.dat"
REFUSAL_DATA="${fault_prefix}nomanifest" REFUSAL_ABSENT=/data/pocketmine.yml expect_level_refusal \
  "a zone folder core generated, with a level.dat and no manifest" "$refused_unseeded holds no level-manifest.json with a content_sha256"
REFUSAL_DATA="${fault_prefix}nodat" REFUSAL_ABSENT=/data/pocketmine.yml expect_level_refusal \
  "a zone folder with a manifest and no level.dat" "$refused_unseeded holds no readable level.dat"
REFUSAL_DATA="${fault_prefix}file" REFUSAL_ABSENT=/data/pocketmine.yml expect_level_refusal \
  "a zone path that is a file" "$refused_unseeded is not a folder"
REFUSAL_DATA="${fault_prefix}unreadable" REFUSAL_ABSENT=/data/pocketmine.yml expect_level_refusal \
  "a seeded zone folder the server's user cannot read" "$refused_unseeded cannot be read by this user"

# The policy of the instance in the production compose file, never a copy of it.
instance_restart="$(awk '/^  [a-z]+:$/ { in_instance = ($1 == "instance:") } in_instance && /^    restart:/ { print $2 }' "$DIR/production/compose.yaml")"
if [ -n "$instance_restart" ] && [ "$(wc -l <<<"$instance_restart")" -eq 1 ]; then
  pass "the production compose file names one restart policy for the instance: $instance_restart"
else
  fail "the production compose file names no single restart policy for the instance: '$instance_restart'"
  instance_restart=unless-stopped
fi

# RIFTAL_SEED_CHOWN is the first thing the boot refuses, so a park shows the
# gate runs ahead of every refusal.
# container-cleanup: keep the restart policy needs the container to outlive each exit, and cleanup removes it
docker run -d --restart "$instance_restart" --name "$park" -m 1g --cpus 1 --network none \
  --health-interval 1s --health-start-period 1s -v "$empty_vol:/data" -e RIFTAL_SEED_CHOWN=1 "$image:$tag_n" >/dev/null
gate_line="RIFTAL BOOT LOOP: 3 starts each under 120 s apart, PocketMine not started, container parked"
parked_log=""
for _ in $(seq 1 60); do
  parked_log="$(docker logs "$park" 2>&1 || true)"
  grep -qxF -- "$gate_line" <<<"$parked_log" && break
  sleep 1
done
parked_state="$(docker inspect --format '{{.State.Status}} {{.RestartCount}}' "$park" || true)"
if [ "$parked_state" = "running 2" ] && [ "$(grep -cxF -- "$gate_line" <<<"$parked_log")" -eq 1 ] \
  && [ "$(grep -c '^start-release.sh: RIFTAL_SEED_CHOWN is set' <<<"$parked_log")" -eq 2 ]; then
  pass "two refused starts under restart: $instance_restart and the third parks Up, printing the gate's line"
else
  fail "the refused container is '$parked_state' and logged: $parked_log"
fi
parked_health="$(await_health "$park" unhealthy)"
if [ "$parked_health" = unhealthy ]; then
  pass "the parked container reads unhealthy"
else
  fail "the parked container reads '$parked_health'"
fi
if [ -z "$(docker run --rm -m 1g --cpus 1 -v "$empty_vol:/data" --entrypoint find "$image:$tag_n" /data -mindepth 1)" ]; then
  pass "the parked container wrote nothing to /data"
else
  fail "the parked container wrote to /data"
fi
docker stop -t 10 "$park" >/dev/null
docker rm -v "$park" >/dev/null

# Every argument of a booted instance but its volumes, its RIFTAL_PLUGINS, its
# extras and its image. The database is never there, since the boots run with no
# network, so the wait for it is off unless a case turns it on.
boot_args=(--health-interval 2s --health-start-period 1s
  -e INSTANCE_ID=selftest -e RIFTAL_DB_HOST=dbhost.test -e RIFTAL_DB_SCHEMA=riftal_test
  -e RIFTAL_DB_PASSWORD_ACCOUNTS=x -e RIFTAL_DB_PASSWORD_MINES=x
  -e RIFTAL_DB_PASSWORD_RANKS=x -e RIFTAL_DB_PASSWORD_ECONOMY=x
  -e RIFTAL_DB_PASSWORD_CELLS=x -e RIFTAL_DB_PASSWORD_EFFECTS=x -e RIFTAL_DB_PASSWORD_ITEMS=x
  -e RIFTAL_DB_PASSWORD_GANGS=x -e RIFTAL_DB_PASSWORD_RIOTS=x -e RIFTAL_DB_PASSWORD_PLOTS=x
  -e RIFTAL_DB_PASSWORD_RARES=x -e RIFTAL_DB_PASSWORD_WELCOME=x -e RIFTAL_DB_PASSWORD_FEEDBACK=x
  -e "RIFTAL_LEVEL_ZONES=smoke_a smoke_b" "${ice_args[@]}"
  -e "POCKETMINE_ARGS=--level-name=smoke_a --xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0"
  -e RIFTAL_DB_WAIT_SECONDS=0)

# $1 tag, $2 RIFTAL_PLUGINS, $3 log file, then more arguments of docker run.
# Boots on the shared volumes.
boot() {
  local tag="$1" plugins="$2" log="$3"
  shift 3
  serve "$log" -v "$data_vol:/data" -v "$plugins_vol:/plugins" "${boot_args[@]}" -e "RIFTAL_PLUGINS=$plugins" "$@" "$image:$tag"
}

# A boot that waits for a database it can never reach is refused after the wait,
# on a volume of its own, since the refusal comes after /data is written.
docker volume create "$restart_vol" >/dev/null
serve "$work/db-wait.log" -v "$restart_vol:/data" -v "$plugins_vol:/plugins" "${boot_args[@]}" -e RIFTAL_PLUGINS= \
  -e RIFTAL_DB_WAIT_SECONDS=3 "$image:$tag_n"
if grep -qF 'start-release.sh: dbhost.test did not answer on port 3306 within 3s' "$work/db-wait.log" \
  && ! grep -q 'Done (' "$work/db-wait.log"; then
  pass "a boot whose database never answers is refused after RIFTAL_DB_WAIT_SECONDS, before PocketMine starts"
else
  fail "the database wait did not refuse the boot: $(tail -3 "$work/db-wait.log")"
fi

# $1 a container, $2 how many times its log must hold 'Done (' for it to be up.
# Waits up to 120 s.
await_done() {
  local i
  for i in $(seq 1 120); do
    [ "$(docker logs "$1" 2>&1 | grep -c 'Done (' || true)" -ge "$2" ] && return 0
    sleep 1
  done
  return 1
}

# $1 a restart policy. Runs the release image detached with its stdin open, as
# deploy/production/compose.yaml does, on a volume of its own.
start_policy_instance() {
  # container-cleanup: keep the restart policy needs the container to outlive each exit, and cleanup removes it
  docker run -d -i --restart "$1" --name "$restartc" -m 2g --cpus 2 --network none \
    -v "$restart_vol:/data" -v "$plugins_vol:/plugins" "${boot_args[@]}" -e RIFTAL_PLUGINS= "$image:$tag_n" >/dev/null
}

# What an engine's shutdown at a host's reboot does to the instance: SIGTERM to
# PID 1, which leaves Docker with no manual stop on record. `docker kill` would
# record one, and a real reboot is not tried here.
start_policy_instance "$instance_restart"
if await_done "$restartc" 1 && docker exec "$restartc" sh -c 'kill -TERM 1' && await_done "$restartc" 2 \
  && [ "$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$restartc")" = "true 1" ] \
  && [ "$(docker logs "$restartc" 2>&1 | grep -c 'Stopping other threads' || true)" -eq 1 ]; then
  pass "SIGTERM to PID 1 saves, closes cleanly and the engine starts the instance again under $instance_restart"
else
  fail "the instance did not come back after SIGTERM under $instance_restart: $(docker inspect --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' "$restartc"), $(docker logs --tail 5 "$restartc" 2>&1)"
fi
docker stop -t 60 "$restartc" >/dev/null 2>&1 || true
sleep 8
if [ "$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' "$restartc")" = "exited 0 1" ]; then
  pass "an operator's docker stop exits 0, records a manual stop, and the instance stays down under $instance_restart"
else
  fail "the instance after docker stop under $instance_restart is '$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' "$restartc")'"
fi
docker rm -v "$restartc" >/dev/null

# The same SIGTERM under on-failure, the policy of the alpha compose file: the
# instance exits 0 and is not started again.
start_policy_instance on-failure
if await_done "$restartc" 1 && docker exec "$restartc" sh -c 'kill -TERM 1'; then
  sleep 8
fi
if [ "$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' "$restartc")" = "exited 0 0" ]; then
  pass "under on-failure the same SIGTERM leaves the instance down with exit 0 and no restart"
else
  fail "on-failure after SIGTERM is '$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' "$restartc")'"
fi
docker rm -v "$restartc" >/dev/null

# $1 tag, $2 RIFTAL_PLUGINS, $3 version the tag's stub phars carry.
check_boot() {
  local tag="$1" plugins="$2" version="$3" log="$work/boot-$1-$$.log"
  local label want_roster got_roster want_enabled got_enabled files=(RiftalCustody.phar RiftalAccounts.phar contracts.phar RiftalEffects.phar RiftalItems.phar "${SHIPPED_PLUGINS[@]}" RiftalCapture.php) p
  for p in ${plugins//,/ }; do files+=("$p.phar"); done
  boot "$tag" "$plugins" "$log"

  label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.phars"}},{{index .Config.Labels "org.riftal.script-plugins"}}' "$image:$tag")"
  want_roster="$(for p in "${files[@]}"; do tr , '\n' <<<"$label" | grep "^$p=" | sed 's/^\(.*\)=\(.*\)$/\2  \1/'; done | sort)"
  got_roster="$(sed -n 's/^roster //p' "$log" | sort)"
  if [ "$(wc -l <<<"$want_roster")" -eq "${#files[@]}" ] && [ "$got_roster" = "$want_roster" ]; then
    pass "$tag loaded the roster phars its label names, ${#files[@]} of them"
  else
    fail "$tag roster differs from its label. label: $want_roster / loaded: $got_roster"
  fi

  want_enabled="$(for p in "${files[@]}"; do n="${p%.*}"; v="$version"; [[ $p = *.php ]] && v="$(sed -n 's/^ \* @version //p' "$DIR/../images/plugins/$p")"; [ "$n" = contracts ] && n=RiftalContracts; echo "$n v$v"; done | sort)"
  got_enabled="$(sed -n 's/.*Enabling \([A-Za-z]* v[0-9.]*\).*/\1/p' "$log" | sort)"
  if [ "$got_enabled" = "$want_enabled" ]; then
    pass "$tag enabled exactly its roster at version $version"
  else
    fail "$tag enabled: $got_enabled / expected: $want_enabled"
  fi

  if grep -q 'v0\.0\.1' "$log"; then
    fail "$tag touched a stale phar in /plugins"
  else
    pass "$tag touched no stale phar in /plugins"
  fi
  if grep -Eq 'CRITICAL|ERROR|EMERGENCY|Exception' "$log"; then
    fail "$tag logged an error: $(grep -E 'CRITICAL|ERROR|EMERGENCY|Exception' "$log" | head -3)"
  else
    pass "$tag log holds no error"
  fi
  if grep -q 'Stopping other threads' "$log"; then
    pass "$tag stopped cleanly on stop"
  else
    fail "$tag did not reach its shutdown line: $(tail -5 "$log")"
  fi
}

levels_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.levels"}}' "$image:$tag_n")"
index_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.world-index-sha256"}}' "$image:$tag_n")"
log_n="$work/boot-$tag_n-$$.log"
log_m="$work/boot-$tag_m-$$.log"

HEALTH_FILE="$work/health" WHILE_UP=read_answers check_boot "$tag_n" "RiftalMines,RiftalRanks, RiftalCells RiftalEconomy" 1.0.0
if [ "$(cat "$work/health" 2>/dev/null)" = healthy ]; then
  pass "the booted instance reads healthy by the image's healthcheck"
else
  fail "the booted instance reads '$(cat "$work/health" 2>/dev/null)', not healthy"
fi
if [ "$(cat "$work/answers")" = "pong 0/20 nethernet 0/20 query none" ]; then
  pass "the booted instance gives its counts and answers no query"
else
  fail "the booted instance answers: $(cat "$work/answers")"
fi
if [ "$(grep -cF ']: Preparing world "smoke_a"' "$log_n")" -eq 1 ] && [ "$(grep -cF ']: Preparing world "smoke_b"' "$log_n")" -eq 1 ] \
  && ! grep -qF 'Generating spawn terrain' "$log_n"; then
  pass "the first boot prepared the default level and the zone its worlds section names, each once, and generated none"
else
  fail "the first boot's levels: $(grep -E 'Preparing world|Generating spawn' "$log_n")"
fi
if loads="$(bash "$DIR/../images/loads-check.sh" "$log_n")"; then
  pass "the first boot reads LOADS with RiftalCustody enabled before the first level: $loads"
else
  fail "the first boot does not read LOADS: $loads"
fi
missing=""
for entry in ${levels_label//,/ }; do
  zone="${entry%%=*}"
  hashes="${entry#*=}"
  grep -qF "seed-levels: $zone seeded at /data/worlds/$zone content_sha256=${hashes%%:*} tree_sha256=${hashes##*:}" "$log_n" \
    || missing+=" $zone"
done
if [ "$(wc -w <<<"${levels_label//,/ }")" -eq 2 ] && [ -z "$missing" ]; then
  pass "the first boot on an empty /data seeded both zones with the tag's hashes"
else
  fail "the first boot did not seed:$missing, label $levels_label: $(grep seed-levels "$log_n")"
fi
delivered="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint sha256sum "$image:$tag_n" \
  /data/plugin_data/{RiftalRanks,RiftalRiots,RiftalEconomy,RiftalMines,RiftalGangs,RiftalPlots,RiftalWelcome}/world_index.json | cut -d' ' -f1 | sort | uniq -c | tr -s ' ')"
if [ "$delivered" = " 7 $index_label" ]; then
  pass "the index reached the seven plugin folders, each equal to the image's"
else
  fail "the delivered indexes were: $delivered, the image's is $index_label"
fi
cfg="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint cat "$image:$tag_n" \
  /data/plugin_data/RiftalMines/config.yml /data/plugin_data/RiftalAccounts/config.yml \
  /data/plugin_data/RiftalCells/config.yml /data/plugin_data/RiftalEffects/config.yml \
  /data/plugin_data/RiftalRanks/config.yml /data/plugin_data/RiftalEconomy/config.yml \
  /data/plugin_data/RiftalItems/config.yml)"
if [ "$(grep -c '^  host: "dbhost.test"' <<<"$cfg")" -eq 7 ] && [ "$(grep -c '^  schema: "riftal_test"' <<<"$cfg")" -eq 7 ] \
  && grep -q '^  username: "cells"' <<<"$cfg" && grep -q '^  username: "effects"' <<<"$cfg" \
  && grep -q '^  username: "ranks"' <<<"$cfg" && grep -q '^  username: "economy"' <<<"$cfg" \
  && grep -q '^  username: "items"' <<<"$cfg"; then
  pass "the Mines, Accounts, Cells, Effects, Ranks, Economy and Items configs carry the given host and schema, the last five their own logins"
else
  fail "the rendered configs lack the given host or schema, or a login: $cfg"
fi
if [ "$(grep -c '^  password: ""' <<<"$cfg")" -eq 7 ]; then
  pass "the rendered configs hold no password"
else
  fail "a rendered config holds a password: $cfg"
fi
resource_packs=(bbstudio_RP.mcpack riftal_effects_RP.mcpack riftal_items_RP.mcpack)
want_sums="$(cd "$DIR/../images/plugins/resource_packs" && sha256sum "${resource_packs[@]}")"
staged="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --workdir /data/resource_packs --entrypoint sh "$image:$tag_n" -c \
  "sha256sum ${resource_packs[*]}; cat resource_packs.yml" || true)"
if [ "$(sed -n "1,${#resource_packs[@]}p" <<<"$staged")" = "$want_sums" ] \
  && grep -q '^force_resources: true$' <<<"$staged" \
  && [ "$(sed -n 's/^  - //p' <<<"$staged")" = "$(printf '%s\n' "${resource_packs[@]}")" ]; then
  pass "the boot staged the committed packs and a resource_packs.yml that forces them into /data"
else
  fail "/data/resource_packs after the boot: $staged"
fi
want_pit="$(cd "$DIR/../designer/pit" && sha256sum pit_index.json mine_sets/*.bin)"
for plugin in RiftalMines RiftalRanks RiftalCells RiftalEffects RiftalRares RiftalWelcome RiftalFeedback; do
  got_pit="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --workdir "/data/plugin_data/$plugin" \
    --entrypoint sh "$image:$tag_n" -c 'sha256sum pit_index.json mine_sets/*.bin' || true)"
  if [ "$got_pit" = "$want_pit" ]; then
    pass "the boot delivered the committed pit index and mine sets into $plugin's data folder"
  else
    fail "$plugin's data folder after the boot holds: $got_pit"
  fi
done
# $1 ice-udp-mux, $2 the last port, $3 the advertised address, $4 a copy of the
# file the volume held before the boot, or nothing for core's default. Compares
# the parsed /data/pocketmine.yml with that file carrying the three values, a
# worlds section that names smoke_b alone, and no other difference.
pm_yml_is() {
  local before=() source=phar:///opt/pocketmine/PocketMine-MP.phar/resources/pocketmine.yml
  if [ -n "${4:-}" ]; then
    before=(-v "$4:/before.yml:ro")
    source=/before.yml
  fi
  docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data:ro" "${before[@]}" --entrypoint php "$image:$tag_n" -r '
    [, $source, $mux, $high, $address] = $argv;
    $want = yaml_parse(file_get_contents($source));
    $want["transport"]["nethernet"]["ice-udp-mux"] = $mux === "true";
    $want["transport"]["nethernet"]["port-range"] = [19140, (int) $high];
    $want["transport"]["nethernet"]["advertise-addresses"] = [$address];
    $want["worlds"] = ["smoke_b" => []];
    $got = yaml_parse(file_get_contents("/data/pocketmine.yml"));
    if ($got !== $want) { var_export($got); exit(1); }
  ' -- "$source" "$1" "$2" "$3"
}
if out="$(pm_yml_is false 19160 127.0.0.1 2>&1)"; then
  pass "an empty /data got core's default pocketmine.yml with the mux-off range, 127.0.0.1 advertised and smoke_b the only zone in its worlds section"
else
  fail "the first boot's pocketmine.yml is: $out"
fi
docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data" --entrypoint php "$image:$tag_n" -r '
  $c = yaml_parse(file_get_contents("/data/pocketmine.yml"));
  $c["settings"]["shutdown-message"] = "kept by the start command";
  $c["transport"]["nethernet"]["mtu"] = 1180;
  $c["operator-key"] = ["on" => "off", "list" => [1, "2", null]];
  $c["worlds"] = ["stale" => ["seed" => 1], "smoke_b" => ["generator" => "flat"]];
  file_put_contents("/data/pocketmine.yml", yaml_emit($c, YAML_UTF8_ENCODING));'
docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data:ro" --entrypoint cat "$image:$tag_n" \
  /data/pocketmine.yml >"$work/pm-before.yml"
chmod 0644 "$work/pm-before.yml"
# Twelve archived logs whose modification times run against their names, beside
# a file that is not one.
docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data" --entrypoint sh "$image:$tag_n" -c '
  cd /data/log_archive && echo kept >notes.txt &&
  for d in 01 02 03 04 05 06 07 08 09 10 11 12; do
    echo "$d" >"server.2026-01-${d}T00.00.00.0.log" && touch -d "2026-02-01 -${d} days" "server.2026-01-${d}T00.00.00.0.log"
  done'
# $1 and $2 the first and the last day of ten archived logs. Prints what the
# archive then lists.
archive_of() {
  local d
  echo notes.txt
  for d in $(seq -w "$1" "$2"); do echo "server.2026-01-${d}T00.00.00.0.log"; done
}
log_mux="$work/boot-mux-$$.log"
boot "$tag_n" "" "$log_mux" -e RIFTAL_NETHERNET_ICE_PORTS=19140-19140 -e RIFTAL_NETHERNET_ICE_UDP_MUX=true \
  -e RIFTAL_NETHERNET_ADVERTISE=203.0.113.10
if out="$(pm_yml_is true 19140 203.0.113.10 "$work/pm-before.yml" 2>&1)" && grep -q 'Stopping other threads' "$log_mux" \
  && ! grep -Eq 'CRITICAL|ERROR|EMERGENCY|Exception' "$log_mux"; then
  pass "a boot with the mux pair changed the three values and the worlds section of an edited pocketmine.yml, and no other, leaving no stale entry"
else
  fail "after the mux boot: $out $(grep -E 'CRITICAL|ERROR|EMERGENCY|Exception' "$log_mux"; tail -5 "$log_mux")"
fi
archived="$(docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data:ro" --entrypoint sh "$image:$tag_n" -c \
  'test -s /data/server.log && ls -A /data/log_archive' || true)"
if [ "$archived" = "$(archive_of 03 12)" ] && grep -qxF 'log archive: the newest 10 are kept, checked every 86400s' "$log_mux"; then
  pass "a boot kept the newest ten archived logs, the file beside them and server.log, and checks again each day"
else
  fail "a boot over twelve archived logs left: $archived, and logged: $(grep 'log archive' "$log_mux")"
fi
# Every boot from here reuses /data, so each must replace the read-only copies
# already on it.
check_boot "$tag_m" "RiftalEconomy" 2.0.0
if [ "$(grep -c 'seed-levels: smoke_[ab] present at' "$log_m")" -eq 2 ] && ! grep -qE 'seeded at|LEVEL DIFFERS' "$log_m"; then
  pass "the second boot seeded nothing and logged no LEVEL DIFFERS"
else
  fail "the second boot seeded or logged a difference: $(grep -E 'seed-levels|LEVEL' "$log_m")"
fi
docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint sed "$image:$tag_n" \
  -i "s/\"content_sha256\": \"[0-9a-f]*\"/\"content_sha256\": \"$content_other\"/" /data/worlds/smoke_b/level-manifest.json
docker run --rm -m 1g --cpus 1 --user root -v "$data_vol:/data" --entrypoint touch "$image:$tag_n" /data/owned_by_root
check_boot "$tag_n" "" 1.0.0
if grep -qF 'Detected 1 files in /data not owned by the user "pocketmine"' "$log_n" && grep -qxF /data/owned_by_root "$log_n" \
  && ! grep -qF 'not owned by the user' "$log_m"; then
  pass "a boot over a file another user owns names it in a warning, and the boot before it warned of none"
else
  fail "the warnings were: third boot $(grep -A3 'WARNING ===' "$log_n"), second boot $(grep -A3 'WARNING ===' "$log_m")"
fi
want_differs="LEVEL DIFFERS smoke_b seeded=$content_other tag=$content_b"
if [ "$(grep -c 'LEVEL DIFFERS' "$log_n")" -eq 1 ] && grep -qxF "$want_differs" "$log_n"; then
  pass "a volume whose seeded zone has another content_sha256 booted and logged: $want_differs"
else
  fail "the differing zone was not logged as '$want_differs': $(grep -E 'LEVEL' "$log_n")"
fi

# A config.yml an earlier build saved, which the boot below must not keep. The
# stub plugins save none, so any left afterwards is this one.
docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data" --entrypoint sh "$image:$tag_n" -c \
  'for p in RiftalAnvil RiftalEnchants RiftalLogo; do mkdir -p /data/plugin_data/$p && echo "enchants: {}" >/data/plugin_data/$p/config.yml && touch /data/plugin_data/$p/other; done; printf "enabled: false\n" >/data/plugin_data/RiftalLogo/config.yml'
check_boot "$tag_n" "RiftalGangs RiftalRiots RiftalPlots RiftalAnvil RiftalLogo RiftalRares RiftalWelcome RiftalEnchants RiftalFeedback" 1.0.0
cfg="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint cat "$image:$tag_n" \
  /data/plugin_data/RiftalGangs/config.yml /data/plugin_data/RiftalRiots/config.yml /data/plugin_data/RiftalPlots/config.yml \
  /data/plugin_data/RiftalRares/config.yml /data/plugin_data/RiftalWelcome/config.yml)"
feedback_cfg="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint cat "$image:$tag_n" /data/plugin_data/RiftalFeedback/config.yml)"
if grep -qx '  host: "dbhost.test"' <<<"$feedback_cfg" && grep -qx '  schema: "riftal_test"' <<<"$feedback_cfg" \
  && grep -qx '  username: "feedback"' <<<"$feedback_cfg" && grep -qx '  password: ""' <<<"$feedback_cfg" \
  && grep -qx 'ai: true' <<<"$feedback_cfg" && grep -qx 'safety_reader: true' <<<"$feedback_cfg" \
  && grep -qx "build: \"$tag_n\"" <<<"$feedback_cfg"; then
  pass "the Feedback config carries the given host and schema, the feedback login with no password, ai and safety_reader on and this image's tag as its build"
else
  fail "the rendered Feedback config is: $feedback_cfg"
fi
if [ "$(grep -c '^  host: "dbhost.test"' <<<"$cfg")" -eq 5 ] && [ "$(grep -c '^  schema: "riftal_test"' <<<"$cfg")" -eq 5 ] \
  && grep -q '^  username: "gangs"' <<<"$cfg" && grep -q '^  username: "riots"' <<<"$cfg" && grep -q '^  username: "plots"' <<<"$cfg" \
  && grep -q '^  username: "rares"' <<<"$cfg" && grep -q '^  username: "welcome"' <<<"$cfg"; then
  pass "the Gangs, Riots, Plots, Rares and Welcome configs carry the given host and schema and their own logins"
else
  fail "the rendered configs lack the given host or schema, or a login: $cfg"
fi
if [ "$(grep -c '^  password: ""' <<<"$cfg")" -eq 5 ]; then
  pass "the Gangs, Riots, Plots, Rares and Welcome configs hold no password"
else
  fail "a rendered config holds a password: $cfg"
fi
delivered="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint sha256sum "$image:$tag_n" \
  /data/plugin_data/{RiftalGangs,RiftalRiots,RiftalPlots,RiftalWelcome}/world_index.json | cut -d' ' -f1 | sort | uniq -c | tr -s ' ')"
if [ "$delivered" = " 4 $index_label" ]; then
  pass "Gangs, Riots, Plots and Welcome each hold the image's own world index, with nothing mounted under /etc/riftal"
else
  fail "the delivered indexes were: $delivered, the image's is $index_label"
fi
# Each config stays on /data from the last boot that loaded its plugin, so the
# volume holds all thirteen.
cfg="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint sh "$image:$tag_n" -c \
  'cat /data/plugin_data/*/config.yml' || true)"
if [ "$(grep -c '^  host: "dbhost.test"$' <<<"$cfg")" -eq 13 ] && [ "$(grep -c '^  schema: "riftal_test"$' <<<"$cfg")" -eq 13 ] \
  && ! grep -qE '^[[:space:]]*#|riftal_dev|"mysql"' <<<"$cfg"; then
  pass "all thirteen rendered configs carry the given host and schema and no dev-stack text"
else
  fail "the thirteen rendered configs are: $cfg"
fi
stray="$(docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint sh "$image:$tag_n" -c \
  'find /data/plugin_data/RiftalAnvil /data/plugin_data/RiftalLogo /data/plugin_data/RiftalEnchants -type f 2>/dev/null; true' | sort)"
if [ "$stray" = "$(printf '%s\n' /data/plugin_data/RiftalAnvil/other /data/plugin_data/RiftalEnchants/other /data/plugin_data/RiftalLogo/other)" ]; then
  pass "the Anvil, Enchants and Logo config.yml did not survive the boot, and the file beside each did"
else
  fail "the files in the Anvil, Logo and Enchants data folders are: $stray"
fi

# $1 a config. Prints what the start command renders from it in these boots.
render_of() {
  sed -e '/^[[:space:]]*#/d' -e 's/^  host: .*/  host: "dbhost.test"/' -e 's/^  schema: .*/  schema: "riftal_test"/' "$1"
}

# Prints the Mines config on the shared /data volume.
mines_on_volume() {
  docker run --rm -m 1g --cpus 1 -v "$data_vol:/data" --entrypoint cat "$image:$tag_n" \
    /data/plugin_data/RiftalMines/config.yml
}

# The Mines config on the volume is the one the first boot rendered, since no
# later boot above loads RiftalMines.
docker run --rm -m 1g --cpus 1 --entrypoint cat "$image:$tag_n" \
  /opt/riftal/plugin_data/RiftalMines/config.yml >"$work/mines-baked.yml"
mines_on_volume >"$work/mines-got.yml" || true
if cmp -s "$work/mines-got.yml" <(render_of "$work/mines-baked.yml"); then
  pass "without RIFTAL_MINES_CONFIG the Mines config is the image's with the given host and schema"
else
  fail "without RIFTAL_MINES_CONFIG the Mines config is: $(cat "$work/mines-got.yml")"
fi

override=/etc/riftal-instance/mines.config.yml
sed '/^  \(lumber\|mine_a\|mine_b\|quarry\|farm\): "worlds\//d' "$work/mines-baked.yml" >"$work/mines-own.yml"
# An operator's comment, which the rendered file must not carry.
printf '# riftal_dev password: "x"\n' >>"$work/mines-own.yml"
chmod 0644 "$work/mines-own.yml"
log_own="$work/boot-own-$$.log"
# Adds three newer archived logs beside a running server and waits up to 30 s for
# the oldest three to go.
add_archives() {
  docker exec "$cname" sh -c 'cd /data/log_archive || exit
    for d in 13 14 15; do echo "$d" >"server.2026-01-${d}T00.00.00.0.log"; done
    for i in $(seq 1 30); do [ -e server.2026-01-05T00.00.00.0.log ] || break; sleep 1; done
    test -s /data/server.log && ls -A' >"$work/archived" 2>&1 || true
}
WHILE_UP=add_archives boot "$tag_n" RiftalMines "$log_own" -e RIFTAL_LOG_PRUNE_SECONDS=1 \
  -e "RIFTAL_MINES_CONFIG=$override" -v "$work/mines-own.yml:$override:ro"
if [ "$(cat "$work/archived")" = "$(archive_of 06 15)" ]; then
  pass "a running instance keeps the newest ten archived logs at each interval"
else
  fail "three more archived logs beside a running instance left: $(cat "$work/archived")"
fi
mines_on_volume >"$work/mines-got.yml" || true
if ! cmp -s <(render_of "$work/mines-baked.yml") <(render_of "$work/mines-own.yml") \
  && cmp -s "$work/mines-got.yml" <(render_of "$work/mines-own.yml"); then
  pass "with RIFTAL_MINES_CONFIG the Mines config is the mounted file without its comment, with the given host and schema"
else
  fail "with RIFTAL_MINES_CONFIG the Mines config is: $(cat "$work/mines-got.yml")"
fi
own_line="mines-config $(sha256sum <"$work/mines-own.yml" | cut -d' ' -f1)  $override"
if grep -qxF -- "$own_line" "$log_own" && grep -q 'Stopping other threads' "$log_own" \
  && ! grep -Eq 'CRITICAL|ERROR|EMERGENCY|Exception' "$log_own" && ! grep -q '^mines-config ' "$log_n" "$log_m"; then
  pass "that boot alone logged the mounted file's sha256, held no error and stopped cleanly"
else
  fail "wanted '$own_line' in a clean boot: $(grep -E 'mines-config|CRITICAL|ERROR|EMERGENCY|Exception' "$log_own"; tail -5 "$log_own")"
fi

# $1 the case, $2 the message, then the arguments of docker run that put
# something at $override.
mines_refusal() {
  local what="$1" want="$2"
  shift 2
  expect_level_refusal "$what" "$want" RIFTAL_PLUGINS=RiftalMines RIFTAL_DB_PASSWORD_MINES=x \
    "RIFTAL_MINES_CONFIG=$override" -- "$@"
}

# $1 the case, $2 the message, $3 a sed expression that spoils the instance's
# own config.
spoiled_refusal() {
  local spoiled
  spoiled="$(mktemp "$work/mines-spoiled.XXXXXX")"
  sed "$3" "$work/mines-own.yml" >"$spoiled"
  chmod 0644 "$spoiled"
  mines_refusal "$1" "$2" -v "$spoiled:$override:ro"
}

expect_level_refusal "RIFTAL_MINES_CONFIG without RiftalMines in the roster" "RIFTAL_PLUGINS does not name RiftalMines" \
  "RIFTAL_MINES_CONFIG=$override" -- -v "$work/mines-own.yml:$override:ro"
expect_level_refusal "an empty RIFTAL_MINES_CONFIG" "RIFTAL_MINES_CONFIG names '', which is not a readable file" \
  RIFTAL_PLUGINS=RiftalMines RIFTAL_DB_PASSWORD_MINES=x RIFTAL_MINES_CONFIG=
mines_refusal "a RIFTAL_MINES_CONFIG with no file there" "'$override', which is not a readable file"
mkdir -m 0755 "$work/mines-dir"
mines_refusal "a directory at RIFTAL_MINES_CONFIG" "'$override', which is not a readable file" \
  -v "$work/mines-dir:$override:ro"
cp "$work/mines-own.yml" "$work/mines-unreadable.yml"
chmod 0000 "$work/mines-unreadable.yml"
mines_refusal "an unreadable Mines override" "'$override', which is not a readable file" \
  -v "$work/mines-unreadable.yml:$override:ro"
spoiled_refusal "a Mines override whose host line is indented further" 'which has 0 "  host: " lines' \
  's/^  host: /    host: /'
spoiled_refusal "a Mines override with two schema lines" 'which has 2 "  schema: " lines' '/^  schema: /p'
spoiled_refusal "a Mines override with a misspelt worlds key" "which has no top-level worlds: key" 's/^worlds:/world:/'
spoiled_refusal "a Mines override with a misspelt pit key" "which has no top-level pit: key" 's/^pit:/pits:/'
spoiled_refusal "a Mines override holding a password" "which holds a password" 's/^  password: .*/  password: "x"/'
spoiled_refusal "a Mines override with a password in a flow mapping" "which holds a password" \
  's/^  password: .*/  extra: {password: "x"}/'
spoiled_refusal "a Mines override naming riftal_dev outside its schema line" "which names riftal_dev" \
  's/^  username: .*/  username: "riftal_dev"/'

# The missing zone is refused after the host and schema checks, so reaching it
# shows that an image Mines config nothing renders passed them.
sed 's/^  host: /    host: /' "$work/mines-baked.yml" >"$work/mines-baked-indented.yml"
chmod 0644 "$work/mines-baked-indented.yml"
expect_level_refusal "a lacked zone beside RIFTAL_MINES_CONFIG and an unused image Mines config with no host line" \
  "this image carries no level smoke_c" RIFTAL_PLUGINS=RiftalMines RIFTAL_DB_PASSWORD_MINES=x \
  "RIFTAL_MINES_CONFIG=$override" "RIFTAL_LEVEL_ZONES=smoke_a smoke_c" -- -v "$work/mines-own.yml:$override:ro" \
  -v "$work/mines-baked-indented.yml:/opt/riftal/plugin_data/RiftalMines/config.yml:ro"

# No zone is given, so a boot that misses this refusal is stopped by the level
# checks before it renders anything.
rendered=/data/plugin_data/RiftalMines/config.yml
before="$(mines_on_volume || true)"
if out="$(docker run --rm -m 1g --cpus 1 --network none -v "$data_vol:/data" \
  -e INSTANCE_ID=selftest -e RIFTAL_DB_HOST=dbhost.test -e RIFTAL_DB_SCHEMA=riftal_test -e RIFTAL_DB_PASSWORD_ACCOUNTS=x \
  -e RIFTAL_DB_PASSWORD_EFFECTS=x -e RIFTAL_DB_PASSWORD_ITEMS=x -e RIFTAL_DB_PASSWORD_MINES=x -e RIFTAL_PLUGINS=RiftalMines \
  -e "RIFTAL_MINES_CONFIG=$rendered" "$image:$tag_n" 2>&1)"; then
  fail "a RIFTAL_MINES_CONFIG naming the rendered file was accepted"
elif grep -qF "which this boot overwrites" <<<"$out" && [ -n "$before" ] && [ "$(mines_on_volume || true)" = "$before" ]; then
  pass "a RIFTAL_MINES_CONFIG naming the rendered file is refused and the file is unchanged"
else
  fail "a RIFTAL_MINES_CONFIG naming the rendered file: $out"
fi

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
printf 'all %s assertions passed: each tag loaded its own phars and nothing from /plugins.\n' "$PASSES"

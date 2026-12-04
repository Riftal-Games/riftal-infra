# Go-live runbook

The go-live runbook of the riftal-pm workspace's spec 016 (criterion 6). The
loop rehearses every step but the last on staging, the dev machine. The last,
choosing and paying for a host and opening it to players, is Nasir's, and so
is running any step here on that host. It holds the pre-open steps below; the
steps spec 016's other criteria need join ahead of the last as they land.

The closed alpha's host has its own section, "The alpha host", at the end of
this file. It is the one text Nasir reads on that host once the tree is
extracted there (the riftal-pm workspace's spec 025 criterion 10, ADR 045
item 8).

## 1. Write-latency probe, before the host first takes anyone

The steward's ruling on riftal-pm#1348, item 3. Custody makes two durable
writes on the main thread: a player file write (riftal-game `lib`'s
`DatFilePlayerSave`), for each pickup flush, at most K a tick, and each tile
deposit; and a chunk write (`DurableChunkSave`), for each tile withdrawal.
Tile moves run at most W a tick. The probe times each write with its fsyncs on
the host's storage and passes, as ADR 017 P11 and ADR 025 P7 do, when the
player file write's p99 times K is under 25 ms and the slower tile save's p99,
the slower of the two writes, times W is under 25 ms. A fail means lowering K
or W in tuning and probing again. K cannot go below 2 or W below 1, since
`custody` stops the instance at boot below either (ADR 017 item 5, ADR 025
item 8); a fail at those floors goes to Nasir.

`write-latency-probe.sh` runs `write-latency-probe.php` with the image's `php`
in a throwaway container of the instance's image tag, with `--network none`,
so no port is published, the instance's 2 GB and 2 CPU limits, and a throwaway
`riftal_smoke_latency_*` volume of the instance volume's driver. It boots no
server: no dev bots, no `--riftal-dev-bots`, no xbox-auth change. Both are
removed when it ends. It makes 1,000 writes of each (`WRITES`), 8 KiB player
files and chunks of 16 subchunks of 4 KiB, random so compression flatters
neither. It times storage, not serializing a real player or chunk.

K and W come from the RiftalCustody `config.yml` the instance boots with,
`pickup-flushes-per-tick` and `tile-moves-per-tick`, the values `custody`
enforces; the riftal-pm workspace's `docs/tuning-numbers.md` records why. On a
booted instance that is `plugin_data/RiftalCustody/config.yml` on its volume,
before a first boot `custody/resources/config.yml` in the riftal-game release.
The probe refuses, before starting anything, when either is missing, set twice
or not a positive integer. RiftalCustody's shipped config has no
`tile-moves-per-tick` yet (riftal-game `custody/resources/config.yml` at
`fcf772f`), so until it does the probe refuses on it by design.

On the chosen host, from a checkout of this repository at the release:

```sh
CORE_IMAGE=<the instance's image tag> \
CUSTODY_CONFIG=<path to that config.yml> \
INSTANCE_VOLUME=<the instance's data volume> \
  bash deploy/write-latency-probe.sh
```

Exit 0 is `WRITE LATENCY PASS`, 1 `WRITE LATENCY FAIL` naming the bound over
budget, 2 `WRITE LATENCY REFUSED`, never a pass. An `INSTANCE_VOLUME` with
driver options is refused, since they can name the instance's own storage;
probe a volume made the same way by hand. In CI, `write-latency-selftest.sh`
proves the arithmetic and each refusal, and `write-latency-probe-selftest.sh`
proves on a stub `docker` that the probe volume takes the instance volume's
driver and is the one the probe writes to, and with `--probe` runs the probe
once for real.

Only the probe run on the chosen host is the go-live result. A staging run on
the dev machine, PASS or FAIL, is the rehearsal spec 016 criterion 6 asks for:
the step was performed, not passed. Its number is not read as a verdict, since
the dev machine's shared WSL2 disk and daemon spread it widely from run to run
(riftal-infra#1147, riftal-pm#1367).

## 2. Operator gate closed, before an instance opens

Spec 024 (criterion 8) and the steward's ruling on riftal-pm#1557. On an
instance where `lib`'s `DevGate` is closed, `custody` removes `give`,
`enchant`, `xp` and `defaultgamemode` from the command map at enable, so no
operator and no console can create an item, an enchantment or experience.
`DevGate` is open only with the `riftal-dev-bots` option on, xbox-auth off and
`RIFTAL_DEV_ENV=1`. An offline-mode instance behind the proxy meets the first
two, so the production compose must set no `RIFTAL_DEV_ENV`
(riftal-infra#1424), and this step's log line is what proves it does not.

Before any game instance opens, read its boot log. It must carry a line from
`custody`, once, that ends in exactly this text. The plugin logger puts a
prefix before it, such as `[Server thread/INFO]: [RiftalCustody] `:

```text
Dev gate closed: operator item creation is off. Removed commands: give, enchant, xp, defaultgamemode.
```

An instance whose log carries `Dev gate open: operator item creation is on.`,
or neither line, does not open. Neither line means the instance is not running
a `custody` that carries the rule, or it stopped before enable. An instance
whose log carries this critical line has stopped at enable and does not open
either:

```text
The server default game mode is creative, which no instance with the dev gate closed may run. Set gamemode to survival.
```

The release image already carries `RiftalCustody.phar`, so this step needs no
image change. It reads the log, never the compose file: the compose says what
should happen and the log says what did.

Every operator act on production is Nasir's: the console, `op` and `deop`,
`ops.txt`, bans, kicks, stops and any restore. No agent, script or scenario
performs one there, and none is needed to pass this step.

Rehearse it on staging under spec 016 criterion 6: boot the release image with
the gate closed, quote the line from that boot's log, and cite that log as the
rehearsal. Only a boot on the chosen host is the go-live result, as in step 1.

## 3. Alpha players are told the launch deploy is the last wipe

Nasir's wipe policy, riftal-pm's decision log, 2026-08-29. Alpha state does not
carry across to launch: the launch deploy is the last allowed wipe, the one in
`WIPE.md`, and alpha players are told so ahead of it. riftal-game#62 ships the
notice (`mines/src/RiftalGames/Mines/WipePolicyNotice.php`), sent to every
joining player:

```text
Closed alpha: Wipes between MVPs are allowed and announced in advance. The last allowed wipe is the one entering launch. A wipe clears inventories, builds and balances.
```

This repository has no carry-over procedure and needs none: the pit replan left
one shared pit world, so no zone's state survives into launch either.

Before the launch deploy:

1. Confirm the release image's `RiftalMines.phar` still carries the notice. It
   is a join message, not a boot log line, so read the image, never the source
   tree. A throwaway container with `--network none` prints `NOTICE PRESENT`
   when the phrase is in the phar. Anything else means the image does not carry
   it, and the deploy does not start:

   ```sh
   docker run --rm --network none --entrypoint php <the release image tag> -r \
     'echo str_contains(file_get_contents("phar:///opt/riftal/plugins/RiftalMines.phar/src/RiftalGames/Mines/WipePolicyNotice.php"), "The last allowed wipe is the one entering launch.") ? "NOTICE PRESENT\n" : "NOTICE MISSING\n";'
   ```

2. Confirm Nasir's announcement of the wipe date has gone out to the alpha
   players. The notice promises wipes are announced in advance, and the
   announcement keeps that promise. It is Nasir's act and no agent sends it.

Running the wipe on the host is Nasir's, as `WIPE.md` says. Rehearse it on
staging under spec 016 criterion 6; only the run on the chosen host is the
go-live result, as in step 1.

## 4. Binary log retention confirmed, before the database holds anything

ADR 005 names the MySQL binary log as the only per-change history of a balance,
and `README.md` (Binary log retention) records the retention it must keep: the
log on, `ROW` format, `FULL` row images, 30 days before automatic purge
(riftal-infra#268). `production/compose.yaml` sets those as flags on the
`mysql` service. This step reads them back from the running server, since the
compose says what should happen and the server says what did.

From a checkout of this repository at the release, with the external volumes
created (step 6, Bring-up), start `mysql` alone, so no instance has connected to
it, and wait until it is healthy. Use the same `--env-file` for both commands:

```sh
docker compose --env-file <the env file> -f deploy/production/compose.yaml \
  up -d mysql

docker compose --env-file <the env file> -f deploy/production/compose.yaml \
  exec -T mysql bash -c \
  'MYSQL_HOST=127.0.0.1 MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" bash -s' \
  < deploy/binlog-check.sh
```

The script runs inside the `mysql` container, which publishes no port, and
takes the root password from that container's own environment, so no secret
reaches the host's command line. It must print `binlog-check: PASS` and exit 0.
Exit 1 names each setting that differs, and the database does not open to
players: a server that keeps less than 30 days is a lost audit trail, found
only when it is needed. Any other output, or no output, is not a pass.

Rehearse it on staging under spec 016 criterion 6: start `mysql` from the
production compose on the dev machine, quote the `PASS` line, and cite that run
as the rehearsal. Only the run on the chosen host is the go-live result, as in step 1.

## 5. Image rollback rehearsed

Spec 016 criterion 3. A rollback is the previous tag (`../CLAUDE.md`,
Containers). This step needs two release tags, N and N-1, each saved with
`transfer-images.sh save` and loaded on the checking daemon with `load`, so the
ids it compares are the record's.

```sh
bash deploy/rollback-check.sh <release dir N> <release dir N-1> <evidence dir>
```

It starts MySQL by the production compose's digest and one release instance from
`instances/alpha/instance.env`, Xbox authentication on, all named
`riftal_smoke_rb_<pid>_*`, on an `--internal` network with no port published,
and removes them when it ends. It deploys N, requires the running `{{.Image}}`
to be the record's `R_ID`, prints the labels from the running image and fails
when the tag's `core`, `game` or `infra` part does not start its label. It
writes a marker into `/data` and a row under N into MySQL, stops N with
`docker stop` and requires its `Stopping other threads` line, deploys N-1 and
holds the window, 600 s: still running and `healthy`, `RestartCount`, `StartedAt`
and image id unchanged, no `EMERGENCY`, `ALERT`, `CRITICAL` or `ERROR` line in
the log. Then it reads both markers back.

`ROLLBACK CHECK PASS` with exit 0 is the pass, 1 a finding, 2 a refusal. Tags
whose ops images carry another `grants.sql` or migrations set are refused before
anything starts: that rollback is `ROLLOUT.md`, "When a restore is a rollback".

The proxy image has no record yet (riftal-infra#2), so the report and the
verdict say `proxy image: SKIPPED`. Once it exists, set `PROXY_REF_N`,
`PROXY_ID_N`, `PROXY_REF_PREV` and `PROXY_ID_PREV` and the same run deploys it
beside the instance, compares `org.riftal.waterdog-commit` and `infra-commit`
with its tag and holds it in the same window. A launch with the proxy does not
open with this step still skipped.

Cite the evidence directory's `report.txt` as the rehearsal. Only a run on the
chosen host is the go-live result, as in step 1.

## 6. Backup scheduled, taken and restored under the production compose

Spec 016 criterion 5. Every command here that starts or stops the instance,
takes a set or restores one on a real host is Nasir's. From a checkout of this
repository at the release, in every new shell:

```sh
SECRETS=/etc/riftal/production/secrets.env
TAG=<the release tag>
dc() { docker compose --env-file "$SECRETS" -f deploy/production/compose.yaml "$@"; }
```

`$SECRETS` is placed as `production/secrets.env.example` says. No step sets a
`PRODUCTION_*_VOLUME` variable, which exist so the self-test can use throwaway
volumes.

### Bring-up

On a first bring-up the three external volumes do not exist. This prints
nothing; a name it prints is data already on the host, and is a stop:

```sh
docker volume ls --format '{{.Name}}' | grep -E '^riftal-(mysql|world|sets)$'
```

Then create them, and run step 4 before `migrate`:

```sh
docker volume create riftal-mysql
docker volume create riftal-world
docker volume create riftal-sets
dc up -d mysql
dc run --rm migrate
dc up -d
```

`migrate` passes as in "The alpha host" step 4. LOADS is that section's step 6,
with `instance` for `alpha`.

### Where the schedule is confirmed

`backup` runs a set at once and then every `BACKUP_INTERVAL_SECONDS`, 21600 by
default, and comes back after a reboot:

```sh
docker inspect --format '{{.State.Status}} {{.HostConfig.RestartPolicy.Name}}' "$(dc ps -q backup)"
dc logs --no-color backup | grep -E 'complete at /backups/|backup-loop: run at'
```

The first prints `running unless-stopped`. The first run races the instance's
boot, as in "The alpha host" step 5. The schedule is confirmed when a run one
interval later has logged its own `complete at /backups/<ts>` line. Any `failed`
line after the first run is a finding. Nothing alerts on one, and the sets are
on the same host's disk as the data, so they do not survive its loss.

### A set while the instance runs

```sh
dc exec -T backup bash /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
dc exec -T backup grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
```

The pass is `capture_mode.riftal-world: held <id>` and `capture_fence: <id>`
with the same `<id>`.

### Restore

Run the set and the restore once on the chosen host before it takes anyone,
while it holds no player's data. Stop the instance, then `backup` between two
runs, exactly as "The alpha host" step 7 does, reading
`A="$(dc ps -q instance)"`.

With both stopped, mark the instance's volume, take the set to be restored, and
mark the volume again. This sets `SET` anew: the set restored is this one, not
the one taken above while the instance ran.

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ | tee /data/riftal-restore-before'
dc run --rm backup /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
docker run --rm -m 1g --cpus 1 --network none -v riftal-sets:/backups:ro "riftal/backup:$TAG" \
  grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ >/data/riftal-restore-after'
```

The manifest must print `capture_mode.riftal-world: stopped` and a
`capture_fence: <id>` line. A set without either is not restored.

The next block is conditional, both of its commands. Run it only when
`riftal-world` was just created, on a replacement host or volume: the first
command gives the empty volume the instance's owner, the second starts `mysql`,
which must be healthy before going on. On the host that just took the set above,
run neither.

```sh
docker run --rm --network none -v riftal-world:/data --entrypoint true "riftal/pocketmine-mp:$TAG"
dc up -d mysql
```

Then restore:

```sh
NET="$(docker inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$(dc ps -q mysql)")"
MYSQL_PASSWORD="$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$SECRETS")" \
  docker run --rm -m 1g --cpus 1 --user root --network "$NET" \
  -v riftal-sets:/backups:ro -v riftal-world:/worlds/riftal-world \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD -e MYSQL_DATABASE=riftal_alpha \
  -e "BACKUP_SET=/backups/$SET" "riftal/backup:$TAG" bash /opt/riftal/ops/deploy/restore.sh
```

It must print `restore /backups/<ts>: complete, database riftal_alpha and 1
world volume(s) rebuilt`. Read the state back, then run `migrate` and start the
stack:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-world:/data:ro "riftal/backup:$TAG" \
  bash -c 'cat /data/riftal-restore-before; test ! -e /data/riftal-restore-after && echo after-marker absent'
dc run --rm migrate
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q instance)"
```

Repeat the `inspect` until it prints `healthy`, and only then read the boot log:

```sh
dc logs --no-color --since "$T" instance | grep -E 'seed-levels: .*(present at|seeded at)|LEVEL DIFFERS'
```

The pass is all of:

- the `restore ... complete` line above;
- the read prints the time `tee` printed before the set was taken, and
  `after-marker absent`: the volume holds what it held at backup time and
  nothing written after;
- `migrate` prints `binlog-check: PASS`, `nothing pending, <n> migration(s)
  already applied` with the same `<n>` the bring-up's `migrate` applied, and the
  seven `provisioned login` lines ("The alpha host" step 4): the database rows
  of its migration history came back;
- the instance reads `healthy`, and LOADS passes over the instance's log since
  `$T` ("The alpha host" step 6, with `instance` for `alpha`);
- the boot log holds one `<zone> present at /data/worlds/<zone>; nothing
  seeded` line for each zone `RIFTAL_LEVEL_ZONES` names in
  `instances/alpha/instance.env`, which the production compose reads, and no
  `seeded at` or `LEVEL DIFFERS` line.

Any other result is a stop, and the host takes nobody. The two marker files stay
on the volume; the server reads neither.

A later restore, such as onto a replacement host or volume, restores a set that
already exists: set `SET` to it, take no set and write no marker. The pass is
the list above without the marker read, with `<n>` the count of migrations the
set's release applied.

### Rehearsal

The staging rehearsal is the `checks` job's step "Production compose runs from
the loaded images and restores its own backup" (`alpha-selftest.sh
--production`), run on the pull request for riftal-infra#1427 and on every pull
request and push to `main` after it. On `production/compose.yaml` as committed
it takes a held set while the instance runs, stops it, restores onto fresh
volumes and reads a database row and a file in the level back. Its images carry
stub plugins and the real `RiftalCapture.php`, so it proves the topology and the
mechanism, not the production phars. Only a run on the chosen host is the
go-live result, as in step 1.

## 7. The address NetherNet advertises

This step is Nasir's. In the env file that `--env-file` names, kept outside every
checkout and never committed, set the host's public IPv4 address beside
`INSTANCE_BIND`:

```sh
INSTANCE_ADVERTISE=<the host's public IPv4 address>
```

`production/compose.yaml` passes it to the instance as
`RIFTAL_NETHERNET_ADVERTISE`, and the release image writes it into
`/data/pocketmine.yml` at every start. Unset, it is `127.0.0.1`, and no
NetherNet client outside the host can connect. It takes exactly one IPv4 address;
anything else stops the boot. The release tag must be one built with this start
command. One instance takes at most 21 NetherNet connections at once while
`RIFTAL_NETHERNET_ICE_UDP_MUX` is `false`.

## The alpha host

The riftal-pm workspace's spec 025 criterion 10 and ADR 045 item 8. This
section is read only after spec 025's host bootstrap is done, and done clean:
the archive's sha256 checked `OK`, the archive loaded, R
(`riftal/pocketmine-mp:<tag>`) and B (`riftal/backup:<tag>`) each at the id the
record beside the archive holds, the pair check passed, the tree extracted, and
`sha256sum -c ops.sha256` printing `OK` for every line with `sha256sum
ops.sha256` equal to B's `org.riftal.ops-sha256`. If any bootstrap step printed
anything else, this file is not read from that tree and the archive is not used.

Every step here is Nasir's. No agent runs any of them: the alpha compose's
`backup` and instance start, and `backup.sh` and `restore.sh` run, only in the
CI self-test `alpha-selftest.sh` (spec 025 criterion 8, ADR 027). The other
runbooks travel in the same tree, and their `$INFRA`, `wslc`, `riftal-dev` and
`riftal_dev` blocks are dev-stack commands, never host commands; this section
gives each host step's form.

### What the host needs

A container runtime with `docker compose`, coreutils `sha256sum` for the
bootstrap's checks and step 8, `grep` and `sed` for the reads and the root
password in steps 2 to 7, and `bash` and `awk` for the scripts step 9 runs from
the extracted copy with the host's own `docker` (ADR 045 item 6). Nothing else
is installed: MySQL, the scripts and the SQL run in containers.

### The names every step uses

The release directory holds the archive, its `record`, and the two text files
that travel beside it: `deploy/alpha/compose.yaml` and the definition
`instances/alpha/`, at those paths relative to each other, since the compose
reads the definition as `../../instances/alpha/instance.env`
(`alpha/compose.yaml:43-44`). In every new shell:

```sh
REL=<the release directory>
OPS=<the directory the bootstrap extracted into, holding ops/, sql/ and ops.sha256>
TAG=<the release tag>
SECRETS=/etc/riftal/alpha/secrets.env
dc() { docker compose --env-file "$SECRETS" -f "$REL/deploy/alpha/compose.yaml" "$@"; }
```

`cat "$REL/instances/alpha/image"` must print `riftal/pocketmine-mp:$TAG`. Any
other tag means the definition beside the archive is not this release's, and
nothing below runs.

No step sets `ALPHA_MYSQL_VOLUME`, `ALPHA_DATA_VOLUME`, `ALPHA_SETS_VOLUME` or
`ALPHA_CAPTURE_VOLUME`: they exist so the self-test can point the compose at
throwaway volumes, and on the host the compose's own names apply. No step sets
`ALPHA_BIND` either, so every publish binds `127.0.0.1`. Widening it is
Nasir's act when the alpha opens, from a value no repository holds (spec 025
criterion 4), and is not a step here.

### Step 1. Place the secrets

The alpha compose reads eight secrets, each a `${NAME:?NAME is not set}`
(`alpha/compose.yaml`): `MYSQL_ROOT_PASSWORD`, `RIFTAL_DB_PASSWORD_ACCOUNTS`,
`RIFTAL_DB_PASSWORD_MINES`, `RIFTAL_DB_PASSWORD_RANKS`,
`RIFTAL_DB_PASSWORD_ECONOMY`, `RIFTAL_DB_PASSWORD_CELLS`,
`RIFTAL_DB_PASSWORD_EFFECTS` and `RIFTAL_DB_PASSWORD_BACKUP`. They live only in
`$SECRETS`, outside the release directory and the tree, mode 0600 in a 0700
directory (`README.md`, Secrets outside the repository). Each value is at least
24 characters of `[A-Za-z0-9]`, which the migration runner requires of every
login. Root takes the same form, so step 7 reads the exact value compose reads.
On a first bring-up, with no file there yet:

```sh
install -d -m 0700 /etc/riftal/alpha
test ! -e "$SECRETS" && (umask 077 && for name in MYSQL_ROOT_PASSWORD \
  RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_MINES RIFTAL_DB_PASSWORD_RANKS \
  RIFTAL_DB_PASSWORD_ECONOMY RIFTAL_DB_PASSWORD_CELLS RIFTAL_DB_PASSWORD_EFFECTS \
  RIFTAL_DB_PASSWORD_BACKUP; do
  printf '%s=%s\n' "$name" "$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)"
done >"$SECRETS")
dc config --quiet && echo secrets placed
```

The pass is `secrets placed`. An unset or empty secret stops `dc config` with
that secret's name. A file already there is kept: MySQL takes its root password
from the first start of an empty volume, so a second set of values would lock
the stack out of its own database. Each service receives only its own: root
goes to `mysql` and `migrate`, every login password to `migrate`, the roster's
to the instance and the backup login's to `backup`.

### Step 2. Create the external volumes

The compose marks MySQL's, the instance's and the backup sets' volumes
`external: true`, so no compose command, `down -v` included, removes them (ADR
045 item 4). `riftal-alpha-capture` holds only the capture request, and compose
makes it at `up`. On a first bring-up, `docker volume ls` lists none of the
three. Read the list first:

```sh
docker volume ls --format '{{.Name}}' | grep -E '^riftal-alpha-(mysql|data|sets)$'
```

It prints nothing on a first bring-up. A name it prints is data already on this
host, and creating over it is not this step: stop here and find out whose it
is. Only on an empty read, create the three:

```sh
docker volume create riftal-alpha-mysql
docker volume create riftal-alpha-data
docker volume create riftal-alpha-sets
```

### Step 3. Start MySQL

```sh
dc up -d mysql
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q mysql)"
```

Compose pulls `mysql@sha256:<digest>` from Docker Hub by the digest the
compose pins; it is not in the archive. Repeat the second command until it
prints `healthy`. `unhealthy` is a stop.

### Step 4. Run `migrate`

```sh
dc run --rm migrate
```

`migrate` is under `profiles: [ops]`, so `up` never starts it and it runs only
by name. It runs `binlog-check.sh` and then `run-migrations.sh` from B, with
the migrations and `grants.sql` at `/opt/riftal/sql` (ADR 045 items 3 and 5).
The pass is exit 0 with `binlog-check: PASS`, `applied <n> pending
migration(s)` and one `provisioned login <name> with role <role>` line for each
of `accounts`, `mines`, `ranks`, `economy`, `cells`, `effects` and `backup`.
A `binlog-check` failure stops the migrations, and no instance starts.

### Step 5. Start the stack

```sh
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q alpha)"
dc logs --no-color backup | grep -E 'complete at /backups/|backup-loop: run at'
```

`up` starts `mysql`, `backup` and then the instance, which waits for MySQL to
be healthy and `backup` to be started, so ADR 027's order holds: migration,
then a backup image running, then the instance. Repeat the `inspect` until it
prints `healthy`; R's `HEALTHCHECK` allows a 180 s start period. A container
that stays `starting` or reads `unhealthy` is a stop.

`backup` runs B's `CMD`, `backup-loop.sh`, which runs `backup.sh` at once and
then every `BACKUP_INTERVAL_SECONDS`, 21600 by default. Its first run races the
instance's boot (`alpha-selftest.sh:358-359`), so a `backup-loop: run at <time>
failed` line from that run alone is not a finding. Any later run that logs one
is, since a failed run is logged and the loop keeps going (spec 008 criterion
5).

### Step 6. LOADS

```sh
dc logs --no-color --no-log-prefix --since "$T" alpha \
  | docker run --rm -i -m 1g --cpus 1 --network none "riftal/backup:$TAG" \
    bash -c 'cat >/tmp/boot.log && exec /opt/riftal/ops/images/loads-check.sh /tmp/boot.log'
```

The tree's `images/loads-check.sh` reads the instance's log from this start in
a one-off B container with no network (ADR 045 item 6). The pass is exit 0 and
one `LOADS PASS:` line. `LOADS FAIL` names each failure, and the stack does not
open. `--since "$T"` keeps earlier boots of the same container out of the log.
The same log answers section 2's dev gate line:

```sh
dc logs --no-color --since "$T" alpha | grep -F 'Dev gate closed'
```

### Step 7. The restore, before the alpha opens

Nasir's rehearsal of the restore on this host, with this tag, before anyone
joins (spec 025 criterion 10, spec 008 criterion 3). It runs once on a host
that holds no player's data yet. Every later restore on alpha data is also
Nasir's, in the same form.

Stop the instance with `stop` on its stdin, never a kill, which can corrupt a
level mid-write:

```sh
A="$(dc ps -q alpha)"
T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'stop\n' | docker attach --sig-proxy=false "$A"
docker wait "$A"
docker logs --since "$T1" "$A" 2>&1 | grep -F 'Stopping other threads'
```

The pass is `0` from `docker wait` and the `Stopping other threads` line. On
anything else nothing has been written yet: start the stack again (step 5) and
stop it again. A second unclean stop is a stop.

Then stop `backup` between two runs, so no run of the loop holds the lock or a
database session while the one-off run and the restore work:

```sh
dc logs --no-color --tail 3 backup
dc stop -t 10 backup
```

Stop it only between runs: when the log's last run ends either at `applying
retention` and its `pruning` lines, if any, or at a `backup-loop: run at <time>
failed` line, and no `dumping database` line follows. A run holds its lock
until its `pruning` lines are done, usually under a second, so wait a few
seconds after the last line, read the log again, and stop it only if nothing
new has appeared. `backup-loop.sh` is PID 1 under bash, which ignores SIGTERM,
so it ends `exited 137` after the grace period, harmless between runs
(`LEVEL-REPLACE.md` step 1).

Mark the instance's volume before the set is taken, take the set, and mark it
again after:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ | tee /data/riftal-restore-before'
dc run --rm backup /opt/riftal/ops/deploy/backup.sh
SET=<the <ts> of the line "backup <ts>: complete at /backups/<ts>">
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-sets:/backups:ro "riftal/backup:$TAG" \
  grep -E '^capture_(mode|fence)' "/backups/$SET/manifest.txt"
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data "riftal/backup:$TAG" \
  bash -c 'date -u +%Y-%m-%dT%H:%M:%SZ >/data/riftal-restore-after'
```

The one-off run takes `backup`'s own mounts and its dump login (ADR 045 row
26). Its manifest must print `capture_mode.riftal-alpha-data: stopped` and a
`capture_fence: <id>` line. A set without either is not restored: `restore.sh`
refuses it, and no step here sets `ALLOW_UNCAPTURED_SET` or
`ALLOW_UNFENCED_SET` (spec 025 criterion 9).

Restore that set as root in a one-off B container on the compose's network, in
the form the self-test proves (`alpha-selftest.sh:175-183`). Root's password
comes from the one entry of `$SECRETS` that `mysql` and `migrate` read, into
that one command's environment only:

```sh
NET="$(docker inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$(dc ps -q mysql)")"
MYSQL_PASSWORD="$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$SECRETS")" \
  docker run --rm -m 1g --cpus 1 --user root --network "$NET" \
  -v riftal-alpha-sets:/backups:ro -v riftal-alpha-data:/worlds/riftal-alpha-data \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD -e MYSQL_DATABASE=riftal_alpha \
  -e "BACKUP_SET=/backups/$SET" "riftal/backup:$TAG" bash /opt/riftal/ops/deploy/restore.sh
```

The pass is `restore /backups/<ts>: complete, database riftal_alpha and 1
world volume(s) rebuilt`. `restore.sh` refuses, before it touches anything,
while any other session is connected to MySQL or the instance's `server.lock`
is held, so a refusal naming either means a step above was missed.

Read the state back, then run `migrate`, since the dump carries no roles or
logins (`README.md`, Restore), then start the stack:

```sh
docker run --rm -m 1g --cpus 1 --network none -v riftal-alpha-data:/data:ro "riftal/backup:$TAG" \
  bash -c 'cat /data/riftal-restore-before; test ! -e /data/riftal-restore-after && echo after-marker absent'
dc run --rm migrate
T="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc up -d
docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q alpha)"
```

Repeat the `inspect` until it prints `healthy`, as in step 5, and only then
read the boot log:

```sh
dc logs --no-color --since "$T" alpha | grep -E 'seed-levels: .*(present at|seeded at)|LEVEL DIFFERS'
```

The pass is all of:

- the read prints the time `tee` printed before the set was taken, and
  `after-marker absent`: the volume holds what it held at backup time and
  nothing written after;
- `migrate` prints `binlog-check: PASS`, `nothing pending, <n> migration(s)
  already applied` with the same `<n>` step 4 applied, and the seven
  `provisioned login` lines: the database came back with its history;
- the instance reads `healthy` (step 5), and LOADS passes over the log since
  `$T` (step 6);
- the boot log holds one `<zone> present at /data/worlds/<zone>; nothing
  seeded` line for each zone `RIFTAL_LEVEL_ZONES` names in
  `$REL/instances/alpha/instance.env`, and no `seeded at` or `LEVEL DIFFERS`
  line.

Any other result is a stop, and the alpha does not open on this host. The two
marker files stay on the volume; the server reads neither.

### Step 8. CLIENT on this tag

Read off the host; it runs nothing here. The alpha opens only on a tag that
carries a CLIENT pass of both spec 025 journeys, `m1-alpha-signed-in-join` and
`m1-alpha-unauthenticated-refused`, run on that same tag (the steward's ruling
on riftal-infra#2, its section (3)). Their verdict comments are posted on
riftal-pm#2071. Both must name this `$TAG` and the record's `ARCHIVE_SHA256`
and `R_ID`, and the `instance.env` sha256 they name must equal what this read
prints on the host at the time of the check:

```sh
sha256sum "$REL/instances/alpha/instance.env"
```

The definition beside the archive is what the instance runs, so a pass that
names any other sha256 was earned on a different definition (ADR 046 item 7,
"Matching at GO-LIVE"). A pass on another tag, or a `BLOCKED`, is not a pass
here.

### Step 9. Each release after the first

From the alpha's second release on, the new tag goes through, in this order:
the custody check and the grants check below, step 3, step 4, the stop of the
outgoing instance and `backup` below, step 5, step 6 and step 8. Steps 1 and 2
do not repeat: the secrets and the volumes stay. Step 7 does not repeat
either: it is the rehearsal on a host that holds no player's data yet, and a
later restore takes its form only when Nasir calls for one.

That order changes when `ROLLOUT.md` has instances stop before the release's
migrations run, for a coupled or unaudited change or under A migration that
drops a routine. The stop below, of the instance and `backup`, then comes before
step 4, `ROLLOUT.md`'s window backup runs between that stop and step 4, and
neither starts again before `migrate` has exited 0.

Before the outgoing tag's instance is replaced, and after any restart nobody
asked for, read the instance's logs with `custody-alert-check.sh` in a one-off
B container, the volume mounted read-only and the logs split under `/tmp`, one
file per process lifetime, oldest first (`README.md`, Custody alert check):

```sh
docker run --rm -i -m 1g --cpus 1 --network none -v riftal-alpha-data:/data:ro \
  "riftal/backup:$TAG" bash -s <<'EOF'
set -e
cd /tmp
shopt -s nullglob
cat /data/log_archive/*.log /data/server.log \
  | awk '/\/INFO\]: Loading server configuration/ { n++ } { print > sprintf("life-%03d.log", n) }'
/opt/riftal/ops/deploy/custody-alert-check.sh life-*.log
EOF
```

The pass is exit 0 and one `CUSTODY OK:` line. `CUSTODY ALERT` or exit 2 holds
the release.

Before `migrate` runs on the new tag, run `grants-revoke-check.sh` from the
extracted copy with the host's own `docker`. Each older tag still in use gives
its `grants.sql` out of its own B, and its R and B stay loaded until the
release survives a peak:

```sh
OLD=<the outgoing tag>
docker run --rm --network none "riftal/backup:$OLD" cat /opt/riftal/sql/grants.sql >"$REL/grants-$OLD.sql"
INSTANCE_IMAGE=riftal/pocketmine-mp INSTANCES_DIR="$REL/instances" \
  bash "$OPS/ops/deploy/grants-revoke-check.sh" "$OPS/sql/grants.sql" "$TAG" "$OLD=$REL/grants-$OLD.sql"
```

The pass is exit 0 and one `GRANTS REVOKE OK:` line. Exit 1 names each new
REVOKE and the instance holding the older tag, exit 2 is never a pass, and
either one stops `migrate` from running. A file whose sha256 differs from the
older tag's `org.riftal.grants-sha256` label exits 2.

Before step 5 runs on the new tag, stop the outgoing instance and `backup`.
Step 5's `up` replaces each container on another image, and it stops a
container it replaces with SIGTERM and, 10 s later, a kill, since
`alpha/compose.yaml` sets no `stop_grace_period`. For the instance that is the
kill step 7 forbids, on a level that holds alpha data. For `backup` it can end
a run part way and leave its `.lock` behind (`README.md`, Stale lock sweep,
and `WIPE.md` step 2). Stop the instance as in step 7:

```sh
A="$(dc ps -q alpha)"
T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'stop\n' | docker attach --sig-proxy=false "$A"
docker wait "$A"
docker logs --since "$T1" "$A" 2>&1 | grep -F 'Stopping other threads'
```

The pass is `0` from `docker wait` and the `Stopping other threads` line.
Anything else is a stop, and step 5 does not run. Its `restart: on-failure`
leaves the instance stopped after a clean exit, so nothing starts the outgoing
tag again before step 5. Then stop `backup` between two runs, reading its log
as step 7 says:

```sh
dc logs --no-color --tail 3 backup
dc stop -t 10 backup
```

With both stopped, step 5's `up` replaces them on the new tag and starts
`backup` before the instance, and the new `backup`'s first run races the new
instance's boot as step 5 describes.

Run step 5 with `ALPHA_BIND` unset in the shell and absent from `$SECRETS`,
which `dc` reads for its variables, so the new tag's instance publishes on
`127.0.0.1` only, whatever the outgoing one bound. Steps 6 and 8 pass on it
before the alpha reopens. Reopening is Nasir's widening again, as in "The
names every step uses", and a new bind changes the instance's ports, so `up`
replaces the instance for it: stop it as above first.

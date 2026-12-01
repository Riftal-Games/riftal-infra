# Go-live runbook

The go-live runbook of the riftal-pm workspace's spec 016 (criterion 6). The
loop rehearses every step but the last on staging, the dev machine. The last,
choosing and paying for a host and opening it to players, is Nasir's, and so
is running any step here on that host. It holds the pre-open steps below; the
steps spec 016's other criteria need join ahead of the last as they land.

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

From a checkout of this repository at the release, start `mysql` alone, so no
instance has connected to it, and wait until it is healthy. Use the same
`--env-file` for both commands:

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

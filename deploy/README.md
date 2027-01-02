# Backup and restore

`backup.sh` takes one coordinated snapshot of the shared MySQL database and
every instance's world volume, close enough in time that restoring both
together does not produce an inconsistent state (the `riftal-pm` workspace's
`docs/specs/008-backup-and-restore.md`). `backup-loop.sh` runs it on a
schedule. `restore.sh` rebuilds both from one chosen backup set.

## What one run produces

Under `BACKUP_ROOT` (`/backups` in the `backup` service), one timestamped
directory per run, `<UTC timestamp>/`, holding:

- `mysql.sql`, a `mysqldump --single-transaction` of the shared database.
- `worlds/<volume-name>.tar.gz`, one per world volume found under
  `WORLDS_DIR` (`/worlds`) at run time.
- `manifest.txt`, the timestamp, the database name, and every artifact's
  byte size, so an operator can inspect one run without extracting anything.

A run that fails at any point removes its own partial directory and exits
nonzero rather than leaving a half-written set behind for retention to count
as a real backup.

`backup.sh` never hardcodes which volumes exist or how many; it tars whatever
subdirectories `WORLDS_DIR` holds. What appears there is decided by
`images/compose.yaml`'s `backup` service, which mounts one read-only path per
instance world volume. Splitting a world onto a new instance (`/add-instance`)
adds one line there; the script needs no change, per `CLAUDE.md` hard rule 5.

## The capture fence

A flow that commits a removal in MySQL and only then hands the item to a
player would be copied by a restore if the dump fell before the commit and an
instance's held tick after the delivery. So the run raises the one row of
`capture_fence` before `mysqldump` and lowers it only after the last volume is
verified (riftal-pm ADR 027 item 5). While it is raised, every commit-first
procedure answers `capture_fenced` and the item waits.

The order of a run: take the lock, raise the fence under the run's request id
for `CAPTURE_FENCE_MAX_SECONDS`, dump, write the capture request, wait for the
acks, tar and verify each volume, check that the run's own lease is still live,
delete the request, lower the fence, write the manifest. The check is what
makes a set safe: a lease that lapsed mid-run fails the run with `capture
fence lapsed` and no set is produced. The manifest gains `capture_fence:
<request id>`.

- A raise answering `busy`, or failing, fails the run before the dump. `busy`
  means another run's lease is live.
- The EXIT trap deletes the request and lowers the fence by id on every exit.
  A lower that fails is logged and the lease ends the fence. After a killed
  run, commit-first flows stay refused for the rest of the lease, up to
  `CAPTURE_FENCE_MAX_SECONDS`.
- `backup.sh` refuses to start unless `CAPTURE_FENCE_MAX_SECONDS` is above
  `CAPTURE_HOLD_MAX_SECONDS` and at most 3600, `capture_fence_raise`'s bound.
- The fence is written through `capture_fence_raise` and `capture_fence_lower`,
  which riftal-game's migration 0027 creates and its `grants.sql` grants to
  the dump login's role. The `dump-login` compose service applies no grants
  file (`../images/compose.yaml`), so on a stack where only it has run, the
  role lacks `EXECUTE` on `capture_fence_raise` and every run fails at the
  raise, before the dump. That fails safe: no set is written and no fence is
  left raised. Apply the migrations and grants (`../migrations/README.md`)
  before the first scheduled run.
- `deploy/fence-fixture.sql` is a copy of the table and the two procedures that
  the self-tests load into their throwaway databases.

## The held capture

`backup.sh` never tars a running instance live (riftal-pm ADR 015). After the
dump it writes `/capture/request` on the `riftal-capture` volume, holding a
request id and a lease deadline of `CAPTURE_HOLD_MAX_SECONDS`, and
`RiftalCapture` on each instance holds one tick for it: it saves, stages its
`players/` under `.capture/<request id>/` on the instance's own volume and
writes `.capture/<request id>/ack` there. Per volume under `WORLDS_DIR`, the
run tests `server.lock` with `flock -xn` on the read-only mount:

- **Held.** The instance is running and must ack within
  `CAPTURE_ACK_TIMEOUT_SECONDS`. One that does not, because it lacks the
  plugin, is hung, or only left an ack for another request id, fails the run
  naming the volume. The volume's tar leaves out `players/` and `.capture/` and
  stores the staged copy as `players/`. The manifest says
  `capture_mode.<volume>: held <request id>`.
- **Free, or `server.lock` absent.** The instance is down. The tar is the volume
  as it lies and the manifest says `capture_mode.<volume>: stopped`.

Each volume is listed by name, size and mtime before and after its tar. A
listing that differs, or a `tar` exit that counts as a change, discards the tar
and tars the volume once more under the same request. A second change fails the
run and writes no set. The log names every entry in one listing and not the
other, and each volume's `tar` exit status.

Both modes need util-linux `flock`, which `mysql:8` does not carry, so the
`backup` service runs in the image built from `../images/backup`
(`ubuntu:24.04` plus the MySQL client), tagged `riftal-backup`.

`selftest.sh` builds that image and runs `backup.sh` in it. Its holder
container takes a shared `flock` on `server.lock` as core does, and a shell
responder plays `RiftalCapture`. It covers a held volume with and without an
ack, an ack for another request id or with another id inside it, a free lock and
an absent one. A `tar` shim first on `PATH` runs the image's own `tar`, then
waits until the test has made one write to the volume, then exits with a chosen
status. That fixes both the write and the exit status, so no timing is left to
chance: item-free writes on a held volume, a level file written on a held
volume, `server.log` and `plugin_data/` writes on a down volume, exit 2 and a
signal. Each of five mutants of `backup.sh` must turn its case red.

## The dump login

`backup.sh` dumps as the login `backup`, whose password is
`RIFTAL_DB_PASSWORD_BACKUP`. `../migrations/run-migrations.sh` creates it on
any run with that variable set, grants it `riftal_role_backup`, and rotates it
when the variable changes. On the compose stack the `dump-login` service is
that run, and the `backup` service starts only after it exits 0
(`../images/README.md`). The role holds `SELECT`, `SHOW VIEW` and `TRIGGER`
on the schema and the global `SHOW_ROUTINE`. The last two matter: without
them `mysqldump` still exits 0 and silently leaves every trigger or stored
procedure out of the set. `../migrations/selftest.sh` proves `backup` is
denied `INSERT`, `UPDATE`, `DELETE`, `CREATE TABLE`, `ALTER TABLE`,
`DROP TABLE`, `LOCK TABLES`, `CREATE EVENT`, `CREATE USER` and `GRANT`.
The login writes no table directly. Apart from the password and locks below,
it has two exceptions. The first is the capture fence, which it changes only
through `EXECUTE` on `capture_fence_raise` and `capture_fence_lower`; the
procedures run as their definer, so the login holds no `UPDATE` on the table. The second
is trigger DDL. MySQL ties seeing a trigger to creating and dropping one, so
`TRIGGER` lets `backup` drop any existing trigger in the schema, whatever the
binlog setting, and with it whatever that trigger enforces. With the binlog
on, as `binlog-check.sh` requires, MySQL refuses only `CREATE TRIGGER` to a
login without `SUPER`. With the binlog off, or
`log_bin_trust_function_creators` set, `backup` can create triggers too, and
a `SIGNAL` trigger can block writers. `../migrations/selftest.sh` pins each
of these: the refused create, the accepted drop, and the create once the
guard is lifted.
`backup` can change its own password and default role and take named locks
(`GET_LOCK`), including the runner's `riftal_schema_migrations`, because
those need no privilege. It can take shared row locks
(`SELECT ... FOR SHARE`), because they come with the `SELECT` the dump needs.
Their effect is on availability only: backups or migrations stop, or writers
wait, until the login is reprovisioned or its session ends.
`restore.sh` runs as the admin account, because it drops and recreates
the schema and recreates each procedure under its original `DEFINER`.

## Retention

Two numbers decide which sets survive. `BACKUP_RETENTION` (default 10, see
`images/.env.example`) keeps the newest that many sets. `BACKUP_RETENTION_DAYS`
(default 7) also keeps the newest set of each of the last that many UTC days,
today included, so a day with many sets, each deploy takes at least one, cannot
push every older day out. A set is kept when either number keeps it, so at most
`BACKUP_RETENTION + BACKUP_RETENTION_DAYS - 1` sets stand, 16 at the defaults.
`0` days keeps the newest `BACKUP_RETENTION` and nothing else, and counts every
name as a set.

After a successful run, `backup.sh` lists `BACKUP_ROOT`'s subdirectories and
removes the sets neither number keeps. With days on, a name that is not a
set's timestamp is neither counted nor removed.
Pruning only happens after a run succeeds, so a failed run never deletes a
good backup to make room for the one it never produced.
`deploy/retention-selftest.sh` runs the rule over two simulated weeks.

That listing excludes any `*.partial`, `.lock`, and `.lock.discard.*` entry
outright, so none of the three is ever counted as a backup or pruned as one.
Each is explained where it is produced: Stale `.partial` sweep, Stale lock
sweep, and Orphaned lock-discard sweep, below.

## Stale `.partial` sweep

A `.partial` directory is left behind by a run killed non-gracefully (OOM, a
SIGKILL past the grace period, a host crash) before it could rename itself
into a completed backup set. Retention deliberately never prunes one, since
a fresh `.partial` might be a run still in progress, but nothing else used
to clean these up either, so they could accumulate silently
(riftal-infra#151).

Before each run does anything else, it looks for any `.partial` older than
`PARTIAL_MAX_AGE_MINUTES` (default 360, six hours, see `images/.env.example`)
and removes it, logging the directory it removed and why. A run that old is
never coming back to finish, and a `.partial` younger than the threshold is
always left alone, so a backup genuinely still in progress is never at risk.

## Stale lock sweep

The `$BACKUP_ROOT/.lock` directory (see Concurrency, below) is released only
by the script's own `EXIT` trap, which a hard kill (OOM, a SIGKILL past the
grace period, a host crash) bypasses entirely, unlike `flock`, which the
kernel releases automatically on process death with no equivalent here.
Without a sweep, a lock stranded that way would fail every subsequent run
forever, until an operator manually removes it.

When the claim fails because the lock already exists, `backup.sh` checks its
age. One older than `LOCK_MAX_AGE_MINUTES` (default 90, see
`images/.env.example`) cannot belong to a run still working: a real run's own
mysqldump-plus-tar duration is nowhere near that, so it is presumed abandoned
and cleared. A lock younger than the threshold is left alone and the run
fails fast exactly as before.

Clearing it is a rename, not a delete: the stale `$LOCK_DIR` is moved aside to
a name unique to this run, since `rename(2)` needs its source to still exist,
and only one of two runs racing to steal the same abandoned lock can ever
find it there. The loser's rename fails outright instead of silently
capturing whatever the winner puts at `$LOCK_DIR` next (riftal-infra#175).
Because a rename does not touch what it moves, the run that wins re-checks
its own captured copy's age before trusting it: a directory recreated by
whoever won a concurrent race for the same lock fails that same staleness
test, and the loser hands it straight back and fails fast rather than
deleting a lock someone else legitimately holds. Only once the captured copy
is confirmed still the original abandoned one does the run discard it and
retry the claim. If that retry still fails, something else is genuinely
wrong and the run fails normally rather than retrying further.

A run whose lock is swept while it is still genuinely working, not crashed,
is possible once a lock can be swept at all: `LOCK_MAX_AGE_MINUTES` set too
tight for a slower run at a larger scale, for instance. To keep that from
turning into a second, worse failure, every acquisition stamps a unique
owner token (a PID and this run's own timestamp) inside `$LOCK_DIR/owner`,
and a run only ever removes the lock at exit if that token is still the one
it wrote. A run that finds someone else's token there logs that it no longer
owns the lock and leaves it alone, instead of deleting whoever swept and
reacquired it out from under them.

## Orphaned lock-discard sweep

`$LOCK_DIR.discard.*` is the rename target a stale-lock steal (Stale lock
sweep, above) moves the abandoned lock to, on its way to deciding whether
that lock is genuinely abandoned or was recreated by a competing sweeper.
Either way the steal itself resolves the directory before moving on: it is
renamed back if it turns out to hold someone else's live lock, or removed
with `rm -rf` once the steal is confirmed clean. The same name is where a
claim builds its lock before renaming it into place (see Concurrency,
below). A run killed before renaming or removing the directory leaves it
behind, orphaned (riftal-infra#175, riftal-infra#183).

Right after a run acquires the lock, after the `.partial` sweep above, it
sweeps every `$LOCK_DIR.discard.*` directory it finds, logging each one it
removes. No age filter applies here, unlike the `.partial` and stale-lock
sweeps above: `acquire_lock` only ever returns, as it just has for this run,
once every discard directory it itself created has already been renamed away
or removed, so this run's own discard directory is never still here to sweep.
A discard directory left by a different, still-running process is safe to
sweep too. If that process is stealing a stale lock, its staleness check on
its now-missing discard directory finds nothing, so it takes the existing
"hand it back" branch. If it is claiming the lock, its stamp or rename finds
nothing to act on, so the claim fails. Either way it fails with the same
"another run already holds the lock" error every other contention path
already produces.

## Schedule

`backup-loop.sh` runs `backup.sh` once, then every `BACKUP_INTERVAL_SECONDS`
(default 21600, six hours), forever, inside the `backup` compose service. A
failed run is logged and the loop keeps going, so one bad run does not cost
every backup after it until someone notices the container died.
After a failed run the next try comes after `BACKUP_RETRY_SECONDS`, at most
`BACKUP_RETRY_MAX` times in a row, so a database that was not answering yet is
tried again within minutes; a run that succeeds resets the count.

## Restore

`restore.sh` rebuilds the shared MySQL database and every world volume from
one specific backup set named by `BACKUP_SET` (a directory `backup.sh`
produced, e.g. `/backups/20260928T120000000000000Z`). There is no "latest"
default: an operator restoring after a bad deploy or a corrupted world is
often trying to get back to a point *before* the most recent backup, and a
default that silently picks the newest one can restore straight back into
the bad state.

A restore is destructive by design, not incremental:

- The target database is dropped and recreated before the dump loads, so a
  stale row or table the backup no longer knows about (the dump was taken
  without `--add-drop-table`) cannot survive a restore.
- Each target world directory is cleared before its tar extracts, so a file
  written since the backup (a block broken afterward, a corrupted region
  file) cannot survive next to the restored one.

Both are rebuilt to exactly what the chosen backup set describes, nothing
merged on top.

The dump carries no MySQL roles or logins, so a restore onto a fresh server
leaves every plugin login missing. Run `../migrations/run-migrations.sh`
after every restore, with `GRANTS_FILE` and each `RIFTAL_DB_PASSWORD_<NAME>`
set: it reapplies no recorded migration and rebuilds the roles and logins
(`../migrations/README.md`, Provisioning logins).

Before any of that, `restore.sh` lists every world tar in the set with
`tar -tzf` and fails loudly if any one of them does not extract cleanly. This
runs before the database is touched and before any target directory is
cleared, so a corrupt tar for one world in a multi-world set aborts the whole
restore instead of being found only after earlier worlds have already been
cleared and left neither restored nor in their pre-restore state.

After the tars list cleanly and still before anything is dropped or cleared,
`restore.sh` refuses while any other session is connected to the database
server, whatever that session's default database, because a running instance
would keep writing through the restore. Stop every instance and the `backup`
service first. There is no override. The check reads
`performance_schema.processlist` and refuses rather than guesses when it
cannot see every session:

| Refusal | Meaning |
|---|---|
| `refused: <n> other session(s) are connected to <host>:<port>; close every other connection, instances first` | Another connection is open. Close it and run again |
| `refused: <user> lacks PROCESS, directly or through an active role, so it cannot see every session` | Without `PROCESS` the account sees only its own threads, so a count of 0 proves nothing. Use the admin account |
| `refused: the processlist does not show this session, so it cannot see the others; is performance_schema off?` | The count is not trusted until it includes the script's own connection |
| `refused: the manifest has no valid capture_mode line for every world volume, so the volumes may not share one tick; set ALLOW_UNCAPTURED_SET=1 to restore it anyway` | See below. A missing `manifest.txt` is the same refusal |
| `refused: the manifest has no capture_fence line, ...` | See below |
| `refused: the server.lock of volume <name> is held, so its instance is running; stop it first` | An instance on this host has that volume mounted and running. Stop it. There is no override |
| `cannot give the server.lock of volume <name> the owner of <dir>, so core could not open it; run this as root` | Raised after the database is rebuilt. The restore was not run as root, so it could not give `server.lock` the directory's owner. Run it again as root; it is not reported complete |
| `refused: flock is not installed, so a running instance cannot be detected; run this in the backup image` | `mysql:8` has no `flock`. Run `restore.sh` in the `riftal-backup` image |
| `refused: volume(s) <names> not mounted under <WORLDS_DIR>, so the database would be rebuilt without its level; add a -v line for each` | The run has no mount at `WORLDS_DIR/<name>` for a volume in the set. Raised right after the tars list, before the database is read or any `server.lock` is made. Without it the tar would extract into the container's own filesystem and be lost while the database rolled back. Add the `-v` line |
| `refused: volume(s) <names> not writable under <WORLDS_DIR>, so the level could not be rebuilt after the database was; mount each read-write` | A write into `WORLDS_DIR/<name>` failed, usually a `:ro` mount, or a directory the user cannot write. Raised right after the mount check, before the database is read or any `server.lock` is made. Without it the database would be dropped and reloaded and the run would then fail at the first delete in the volume. Drop the `:ro` |
| `refused: mountpoint is not installed, ...` | Run `restore.sh` in the `riftal-backup` image |

The check reads the moment it runs. A session opened afterwards is not seen.

`restore.sh` runs in the `riftal-backup` image (`../images/backup`), because it
tests each target volume's `server.lock` with `flock`. The processlist sees the
session of an instance on any host, but not an instance that has not connected
yet. The lock sees an instance on this host even before it connects, and an
instance on another host cannot mount these volumes, so both refusals stand.
In two passes, all before the database is touched, it takes an exclusive
`flock -xn` on the `server.lock` of every target volume: the first pass tries each file that exists and writes nothing if one is
held, the second creates and locks the file of each volume that has none. The
locks are held until the script exits. A core start meanwhile opens no world:
it blocks in its own `flock`, or fails to open a file created as root. Each
volume's `server.lock` is left out of the clearing and out of the extract, since
replacing the file would swap the locked inode for one nothing holds. After the
extract the file is given the owner and group of the volume directory, as
extracted, because core opens it for writing as its own user. `chown` keeps the
inode, so the lock still guards it. An instance that was down leaves a free
`server.lock` behind after a crash, which does not refuse. A restore that fails
after the second pass, for example on the database load, can leave a root-owned
`server.lock` in each volume it created one in and the extract has not reached.
Run the restore again as root: the extract gives each the directory's owner.

Before the tars are listed, `restore.sh` refuses a set whose `manifest.txt`
lacks a `capture_mode.<volume>: held <request id>` or
`capture_mode.<volume>: stopped` line for any world tar's volume. That is every
set written before capture modes, and such a set was not taken at one tick.
`ALLOW_UNCAPTURED_SET=1` restores it anyway and prints a warning; reserve it
for a disaster with nothing better.

`restore.sh` also refuses a set whose `manifest.txt` has no `capture_fence:`
line, before it touches anything: `refused: the manifest has no capture_fence
line, so this set may hold an item twice; set ALLOW_UNFENCED_SET=1 to restore it
anyway`. Such a set predates the capture fence, so its dump can hold a
commit-first delivery that a held volume also holds. `ALLOW_UNFENCED_SET=1`
accepts that copy and restores the set as is, without lowering the fence.

After it loads `mysql.sql` from a set that has the line, `restore.sh` runs
`UPDATE capture_fence SET request_id = NULL, raised_until = NULL WHERE id = 1`
as the admin account. The dump holds the row raised by the run that took the
set, and until its lease ended every commit-first flow would answer
`capture_fenced` and the next `backup.sh` run would answer `busy`.

Wiping between MVPs is its own runbook, [`WIPE.md`](WIPE.md). It drops and
recreates the database and clears the levels, `players/` and `plugin_data/`
on every instance volume, and its rollback is this restore with the backup
set taken just before the wipe. Every wipe of alpha or production data is Nasir's.

Replacing one zone's level on a volume that already holds it is
[`LEVEL-REPLACE.md`](LEVEL-REPLACE.md). Its first rollback is a rename of the old folder
back, which touches nothing else; this restore is its fallback and discards the database
and every volume with it. Every swap of alpha or production data is Nasir's.

## Binary log retention

The shared database keeps its binary log for **30 days**
(`binlog_expire_logs_seconds = 2592000`), with the log on, in `ROW` format with
`FULL` row images, and purged automatically once a file is older than that.
The riftal-pm workspace's ADR 005 names the binlog as the only per-change
history of a balance, and hands its retention to this repo (riftal-infra#268).

The production compose, `production/compose.yaml`, sets the four that
`mysql:8` would otherwise default, as `command:` flags on its `mysql` service:
`--binlog-format=ROW`, `--binlog-row-image=FULL`,
`--binlog-expire-logs-seconds=2592000` and `--binlog-expire-logs-auto-purge=ON`.
They are flags only, so the image's entrypoint still starts `mysqld`. The log
itself is on by default and the compose never turns it off.
`.github/scripts/check_production_compose.py` refuses in CI a `mysql` service
that lacks one of the four, sets one to another value or passes
`--skip-log-bin`. The image is held by digest, so a pull moves nothing, and the
flags keep a later digest bump from moving retention.

The dev stack, `images/compose.yaml`, sets nothing and runs on `mysql:8`'s own
defaults. Verified 2026-09-29 on `mysql:8` at repo digest
`mysql@sha256:0744ee5ef89ce6ccfa13de3e579fe6b9e27f93dd70da9c06d2c908b1b193fb8d`,
MySQL 8.4.11, a throwaway container started with no options:

```
log_bin=1 binlog_format=ROW binlog_row_image=FULL
binlog_expire_logs_seconds=2592000 binlog_expire_logs_auto_purge=1
```

`mysql:8` is a floating tag, so that default can move under us on a pull.
`binlog-check.sh` reads those five values from a running server and fails,
naming the setting, if any differs. Run it against a database before relying
on its binlog as history. Against production it is step 4 of `GO-LIVE.md`,
part of bringing it up. `binlog-selftest.sh` runs it in CI against a default
`mysql:8`, which must pass, and against one started with a one-day retention,
which must fail.

What this means for backup and restore:

- **Binlogs are kept, but not backed up.** They live in the MySQL data
  directory (`/var/lib/mysql/binlog.*`), so they survive a container
  replacement on the `riftal-mysql` volume. A backup set holds only
  `mysql.sql` and the world tars; losing the MySQL volume loses every binlog,
  whatever the backups hold.
- **No point-in-time recovery.** `restore.sh` rebuilds the database to the
  moment of one backup set and replays nothing from the binlog, and the dump
  records no binlog position to replay from. Changes after that set are gone
  from the database. On a restore into the same server they stay readable in
  the binlog for an investigation, as long as the files are younger than 30
  days. A restore onto a fresh server starts with no binlog history at all.
- **The binlog outlasts every backup set.** At the default schedule
  (`BACKUP_RETENTION` 10, `BACKUP_RETENTION_DAYS` 7, `BACKUP_INTERVAL_SECONDS`
  21600) the oldest set is under 7 days old, well inside 30 days. Raising
  `BACKUP_RETENTION_DAYS` past 30, or the others so that
  `BACKUP_RETENTION * BACKUP_INTERVAL_SECONDS` passes 30 days, leaves the
  oldest sets older than any change history the binlog still holds.
- **The binlog costs disk on the MySQL volume.** 30 days of row images for
  every write is sized by write volume, not by database size, so watch the
  volume's free space as the alpha grows.

To check the dev stack, with `riftal-mysql` up and the variables set as in
Running it locally, via `wslc`, below:

```sh
wslc run --rm --network riftal-dev \
  -v "$INFRA/deploy:/deploy:ro" \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" \
  mysql:8 bash /deploy/binlog-check.sh
```

## Custody alert check

`custody-alert-check.sh <log> [<log> ...]` reads one instance's logs, one file
per process lifetime, oldest first, and alerts when a RiftalCustody
`emergency` repeats (the riftal-pm workspace's ADR 017 item 4). It reads files
only and stops, restarts or parks nothing; acting on an alert is a separate,
later decision. It prints one `CUSTODY ALERT:` line per finding and exits 1
when two consecutive logs each hold an instance-wide custody stop, when one
player is refused twice or more anywhere in the logs given (names compared
case-insensitively), or when an `EMERGENCY` line mentioning RiftalCustody
matches no known shape, so a reworded custody line alerts rather than going
quiet. Otherwise it prints one `CUSTODY OK:` line and exits 0. Exit 2 is a
usage error, an unreadable log, a log holding more than one boot, a log after
the first holding no boot, or a first log holding no boot but a custody
`EMERGENCY` line, never a pass.

An instance's `server.log` is not one lifetime per file. PocketMine appends to
it across restarts and archives it into `log_archive/` by size, even mid-run
(pmmp-core `src/utils/MainLoggerThread.php:95`, `:137-139`), so one file holds
every boot since the last archive, a restart loop in it would read as one
log's stops, and one lifetime can start in an archive and end in `server.log`.
The check counts each boot's `Loading server configuration` line (pmmp-core
`src/Server.php:813`, logged once per process and never translated) and exits 2
when a file holds more than one. Concatenate a copy of every
`log_archive/*.log`, oldest first, ahead of `server.log`, split that at the
boot line, and pass the pieces in order. Archive names carry their timestamp,
so the glob sorts them oldest first:

```bash
cat log_archive/*.log server.log \
  | awk '/\/INFO\]: Loading server configuration/ { n++ } { print > sprintf("life-%03d.log", n) }'
deploy/custody-alert-check.sh life-*.log
```

Splitting each file on its own would leave the tail of an archived lifetime as
a piece with no boot line, and the empty head piece before it would hide two
consecutive stops, so every piece after the first must hold a boot line or the
check exits 2. `life-000.log`, when written, holds what precedes the oldest
boot line: performance warnings, or the end of a lifetime whose start is no
longer kept. It passes when it holds no custody line, since it then changes no
finding, and exits 2 when it holds one, since that lifetime's start is
missing. A boot's performance warnings come just before its boot line and so
land in the piece before; they carry no custody line. `../images/loads-check.sh`
already fails one boot on any `EMERGENCY` line; this is the view across boots.
A log left out of the middle of the list makes two stops look consecutive or
hides one between them, so give it every lifetime in order. The release image
keeps the newest ten archived logs ("Release image" below), so the oldest
piece can be a lifetime whose start is gone.
`custody-alert-check-selftest.sh` proves each rule in CI against fixture logs.

## Rare census

`rare-census.sh` reads `rare_ledger` against every row that holds an item:
`cell_stash_slots`, `gang_vault_slots` and the `listings` nobody has collected
(riftal-pm spec 035). It reads all of them in one read-only consistent
snapshot, and it finds a serial by walking each item's NBT, container contents
included. It prints:

- `RARE CENSUS DOUBLED:` a serial held more than once, with each place
  (`stash/<account>:<slot>`, `gang_vault/<gang>:<slot>`,
  `auction_house/<listing>`). Exit 1.
- `RARE CENSUS UNREADABLE:` a row that holds a serial tag and is not a whole
  item. Exit 2.
- `RARE CENSUS STORED WITH NO ROW:` a `stored` serial no row holds. No plugin
  moves a serial in one transaction with its item, so this is a move in flight,
  or an item a failure destroyed. Read it against `changed_at` and run again.
  The exit status does not change.
- `RARE CENSUS DAY:` the serials minted and burned per cap day, shard and
  material, beside the shard's cap, marked `OVER CAP` above it. Only embers and
  cores carry a serial, so Rift Shards are not counted.

The caps and the day rollover come from the `config.yml` named by
`RARES_CONFIG`. A running build takes them from its RiftalRares phar, so read
them from the release image of the tag in use. The login is `census`, which
holds `SELECT` on the five tables and nothing else. Provision it once with the
migration runner, after the release's migrations have run, with
`RIFTAL_DB_PASSWORD_CENSUS` added to the secrets file; run it again to rotate
the password. With `TAG`, `NET`, the database name in `MYSQL_DATABASE`, a
release directory `REL`, and `MYSQL_PASSWORD` and `RIFTAL_DB_PASSWORD_CENSUS`
exported:

```bash
docker run --rm -m 1g --cpus 1 --user root --network "$NET" \
  -e MYSQL_HOST=mysql -e MYSQL_PASSWORD -e MYSQL_DATABASE -e RIFTAL_DB_PASSWORD_CENSUS \
  "riftal/backup:$TAG" bash /opt/riftal/ops/migrations/run-migrations.sh
docker run --rm -m 1g --cpus 1 --network none --entrypoint php "riftal/pocketmine-mp:$TAG" -r \
  'readfile("phar:///opt/riftal/plugins/RiftalRares.phar/resources/config.yml");' >"$REL/rares.yml"
MYSQL_PASSWORD="$RIFTAL_DB_PASSWORD_CENSUS" docker run --rm -m 1g --cpus 1 --network "$NET" \
  -e MYSQL_HOST=mysql -e MYSQL_PASSWORD -e MYSQL_DATABASE -e RARES_CONFIG=/rares.yml \
  -v "$REL/rares.yml:/rares.yml:ro" "riftal/backup:$TAG" bash /opt/riftal/ops/deploy/rare-census.sh
```

`rare-census-selftest.sh` runs in CI against `mysql:8` with
`rare-census-fixture.sql`, a copy of the tables, and item bytes the pinned core
wrote.

## Feedback report

`feedback-report.sh [days]` prints the feedback records of the last `days` days
(7 by default) as the root login of the `migrate` service:
`dc run --rm migrate bash /opt/riftal/ops/deploy/feedback-report.sh 7`.
Safety records come first, grouped by account, and an unalerted one is listed
whatever its age. The script's header says what the marks mean. `report-selftest.sh` runs
it inside `images/feedback-worker/selftest.sh`.

## Grants REVOKE check

`grants-revoke-check.sh <new-grants.sql> <release-tag> [<tag>=<grants.sql> ...]`
refuses a `grants.sql` whose REVOKE statements are new against an image tag
that can still run (riftal-infra#944, riftal-pm ADR 008 item 3).
`../migrations/run-migrations.sh` applies the file on every run, and
`/deploy-release` stage 1 runs the migrations before stage 2 rolls instances
one at a time. A REVOKE applied while an instance still runs the previous tag
takes a privilege that instance still needs: every statement that uses it
fails with ERROR 1142 or 1143. The check reads files and lists containers. It
stops, starts and removes nothing.

The check runs in `/deploy-release` stage 1, before the migrations run, and a
refusal stops the migrations from starting.

Each `<tag>=<file>` names the `grants.sql` that tag's plugins were built from.
The operator supplies it out of that tag's ops image. A tag in use with no
mapping is a refusal, never a pass.

A release's two images (see Release image below) carry the sha256 of that file in
the label `org.riftal.grants-sha256`, and the commit in `org.riftal.game-commit`.
The check reads the sha256 with `<runtime> image inspect` of the release image
for every tag in use other than `<release-tag>`. The file itself is in the ops
image of that tag, `riftal/backup:<tag>`, at `/opt/riftal/sql/grants.sql`, and
the operator takes each older tag's file out of that tag's ops image, not from a
checkout, for the `<tag>=<file>` the check needs: it cannot derive the file
itself, and fetching one from a network or a registry is out of scope. A
supplied file whose sha256 differs from the label exits 2, so a file from
another commit exits 2 even when it is valid, and a file taken from the wrong
tag's ops image is refused the same way. A tag whose image has no label, or
cannot be inspected on the runtime, is checked against the supplied file alone.
A label that is not 64 lowercase hex digits exits 2.

`instances/<id>/image` records the tag an instance runs: one line,
`<INSTANCE_IMAGE>:<tag>`, with an optional final LF. The tag matches
`[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}` and is not `latest`. Each immediate
subdirectory of `INSTANCES_DIR` is one instance definition and must hold that
file, a regular readable one, links followed. A top-level entry that is not a
directory, other than `.gitkeep`, is an error, because a definition is a
directory. The scan reads the checkout it runs from, so run it from riftal-infra
`main` at the release commit. A deploy or a rollback of one instance changes its
file, and the same PR sets the compose `image:` lines CI holds to it. Each
service in `alpha/compose.yaml` or `production/compose.yaml` that reads the
instance's `instance.env` names the file's line. In `alpha/compose.yaml`,
`backup` and `migrate` name one tag, which some definition names, and the
definitions name at most one other. In `production/compose.yaml`, `backup` and
`migrate` name `riftal/backup` at the instance's tag, so they change with it.

`instances/alpha/` is the closed alpha's definition: its `image` is the release
tag the alpha runs, and its `instance.env` is the only source of the zone list,
the level name, the roster and the database host and schema, with no secret in
it. `.gitignore` ignores `*.env` and negates `instances/*/instance.env`, so a
definition's `instance.env` is tracked.

A tag is in use when any of these names it:

- a running container;
- a stopped container, listed by `ps -a`;
- an instance definition's `image` file;
- any other file under `INSTANCES_DIR`, links followed, with the line it
  appears on.

Every tag in use other than `<release-tag>` is checked. A REVOKE in the new file
that the older tag's file does not also carry is new against that tag. A REVOKE
the new file drops is not a hazard. Statements compare as a set of texts with
whitespace collapsed, so the check does not see a REVOKE the older file later
undoes with a GRANT of the same privilege: it counts as carried.

| Exit | Output |
|---|---|
| 0 | One `GRANTS REVOKE OK:` line: the REVOKE count, the file, the older tags checked, the tags in use, the runtime, the instance definitions read |
| 1 | One `GRANTS REVOKE REFUSED:` line per new REVOKE and tag, each naming the container or definition that holds the tag |
| 2 | Usage, an unreadable file or instance definition, a definition with no valid `image` file, a top-level entry that is not a directory, a failed definition scan, a failed runtime, an image whose tag cannot be read, a tag in use with no `grants.sql`, a supplied file whose sha256 differs from the tag's label, a label that is not a sha256, or a file outside the dialect below |

Exit 2 is never a pass. The reader accepts the one dialect riftal-game's
`lib/resources/sql/grants.sql` is written in, and exits 2 naming the file and
line on anything else: no `#` or `/* */` comment, quote, backtick, backslash,
`DROP` or client command, and every statement begins with `CREATE ROLE`,
`GRANT` or `REVOKE`. A `--` comment ends at the line end, and no byte may be
other than printable ASCII, tab, CR or LF.

Environment:

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `INSTANCE_IMAGE` | yes | | The image name without its tag, exactly as the runtime reports it |
| `CONTAINER_RUNTIME` | no | `docker` | The runtime command, which may carry arguments |
| `INSTANCES_DIR` | no | `instances/` beside `deploy/` | Where instance definitions are read, whatever the working directory |

What a pass does not cover:

- **One runtime per run.** Containers come from the single `CONTAINER_RUNTIME`
  given, on the one machine it reaches. Run the check once per runtime and per
  machine that runs instances, each with its own `INSTANCE_IMAGE` and its own
  result. A pass on one machine says nothing about another.
- **One reference per run.** `INSTANCE_IMAGE` must be the exact reference the
  runtime reports, registry prefix included. A container under any other
  reference is skipped as not ours, so a mistyped value passes with the
  containers it should have caught unseen. Take it from the runtime's own
  output, for example `docker ps -a --format '{{.Image}}'`, and never from the
  compose file.
- **Mutable references.** A container or definition naming the image with no
  tag, by digest, as `latest`, or known only by id exits 2, because its tag
  cannot be read. A container the listing shows by id, as a runtime shows one
  pulled by digest, is judged by the image name `inspect` reads from its
  configuration, and exits 2 when that is an id too or cannot be read.

Example, with one instance still on `v1` and the release at `v2`:

```sh
INSTANCE_IMAGE=registry.example/riftal/pocketmine-mp \
  deploy/grants-revoke-check.sh new/grants.sql v2 v1=old/grants.sql
```

`grants-revoke-check-selftest.sh` proves each rule in CI against a fake
container runtime that serves labels, and fixture files, and starts no container.

## Release image

`GAME_COMMIT=<sha> GRANTS_SQL=<grants.sql> MIGRATIONS_DIR=<migrations directory>
release-image.sh <phars directory>`, run from a clean checkout of riftal-infra,
builds two images under one tag (ADR 045): the ops image `riftal/backup:<tag>`
first, described under Ops image below, then the release image
`riftal/pocketmine-mp:<tag>`, which runs the instances. The release image is
built on top of the pinned core image, `../images/core-image.sha`, which is
`ubuntu:24.04` underneath and must already be on the daemon, since nothing here
builds or pulls it. The ops image is built from `../images/backup/Dockerfile`,
which pulls `ubuntu:24.04` and its MySQL client packages, so that build needs the
network or a warm cache. The release image adds
eighteen production phars in `/opt/riftal/plugins`: `RiftalCustody.phar`,
`RiftalAccounts.phar`, `contracts.phar`, `RiftalEffects.phar`, `RiftalItems.phar`, `RiftalMines.phar`, `RiftalRanks.phar`,
`RiftalCells.phar`, `RiftalEconomy.phar`, `RiftalGangs.phar`, `RiftalRiots.phar`,
`RiftalPlots.phar`, `RiftalAnvil.phar`, `RiftalLogo.phar`, `RiftalRares.phar`, `RiftalWelcome.phar` and
`RiftalEnchants.phar` and `RiftalFeedback.phar`, from `../images/release/Dockerfile`, and the script
plugins `RiftalDownstreamLimit.php`, `RiftalHeartbeat.php`, `RiftalNetherNetTimeout.php`,
`RiftalDifficulty.php`, `RiftalPitTime.php` and
`RiftalCapture.php` from `../images/plugins`. A
build where `RiftalCapture.php` is missing or empty is refused. So is one that would
hold a dev or test plugin: `../images/plugins/dev-plugins.sh` lists them
(`RiftalDev*`, `RiftalCapture` with anything after it, `DesignBridge*`, `DevTools*`,
`DevFaults*`, `*Probe*` and `CustodyShutdown*`), and each staged plugin's file name
and the name in its `plugin.yml` or `@name` line are both held against it before
`docker build`. A plugin whose name cannot be read is refused too. They are
mode 0444 and owned by root, in directories owned by root, so `pocketmine` can
neither rewrite nor replace one. They sit outside `/data` and `/plugins`,
the base's two VOLUMEs, so a mount or a reused volume cannot hide them there or
keep an older tag's copies. `/plugins` in the image holds no phar. The script
uses only the local Docker daemon and pushes nowhere. A registry is a separate
decision, because a paid one costs money.

The image also carries what an instance needs to join a level (ADR 043):

- `/etc/riftal/world_index.json`, byte for byte `../designer/world_index.json` at
  the infra commit in the tag.
- `/etc/riftal/levels/<zone>/` for every zone with a committed
  `../designer/levels/<zone>.lock.json`, and no other. Each is copied out of the
  daemon's `riftal_smoke_level_<zone>` build volume through the pinned core image.
  The build is refused before `docker build`, naming the zone, when that volume is
  missing, when its `level-manifest.json` `content_sha256` is not the lock's, when its
  file tree does not hash to the manifest's `tree_sha256`, or when the lock's
  `core_image` is not the pinned core image's config digest on this daemon, so every zone is built
  and locked on the daemon that builds the release, against the pinned tag. A build
  with no lock at all is refused too. `LEVEL_LOCKS_DIR` and `LEVEL_VOLUME_PREFIX`
  override the locks directory and the volume prefix, which the self-tests use to
  build from volumes of their own.
- `/etc/riftal/pit/`: `pit_index.json`, the mine position sets and `pit.sha256`
  from `../designer/pit` at the infra commit in the tag. The build is refused
  before `docker build` when they differ from `pit.sha256`.
- `/opt/riftal/boot/deliver-world-index.sh`, `deliver-pit-index.sh`,
  `seed-levels.sh` and `level-args.sh`,
  byte for byte the files in `../images/plugins`, so dev, CI and release run one copy,
  and `/opt/riftal/boot/etc-riftal.sha256`, a `sha256sum` list of the index and of each
  zone's `level-manifest.json`, the record of what the tag delivers.
- `/opt/riftal/boot/dev-plugins.sh`, byte for byte the file in `../images/plugins`.
- `/opt/riftal/boot/boot-gate.sh` and `raknet-ping.php`, byte for byte the files
  in `../images/plugins/restart` (ADR 045 item 2).

All of it is owned by root, files 0444, scripts 0555 and directories 0755, so
`pocketmine` can replace none of it. Two of the labels below record them,
`org.riftal.world-index-sha256` and `org.riftal.levels`, each zone as
`<zone>=<content_sha256>:<tree_sha256>`, comma separated. One image carries every zone
and `RIFTAL_LEVEL_ZONES` selects, so one tag serves every instance.

On every boot `start-release.sh` runs `deliver-pit-index.sh`, after its other
checks have passed. It checks `/etc/riftal/pit` against `pit.sha256` and copies
the index and the sets into the data folders of RiftalMines, RiftalRanks,
RiftalCells, RiftalGangs, RiftalRiots, RiftalEffects, RiftalRares and
RiftalWelcome, and a file that is missing or differs stops the boot.

The image's command is `/opt/riftal/start-release.sh` (`../images/release/`),
not core's `start-pocketmine`, which passes `--plugins=/plugins`. It builds the
roster from `/opt/riftal/plugins` into a `mktemp -d` copy and passes PocketMine that
copy alone, so a mount or a reused volume on `/plugins` is never read. RiftalCustody,
RiftalAccounts, contracts, RiftalEffects, RiftalItems, `RiftalDownstreamLimit.php`, `RiftalCapture.php`,
`RiftalHeartbeat.php`, `RiftalNetherNetTimeout.php`, `RiftalDifficulty.php` and
`RiftalPitTime.php` load everywhere, and a missing one stops the boot. `RIFTAL_PLUGINS` adds
`RiftalMines`, `RiftalRanks`, `RiftalCells`, `RiftalEconomy`, `RiftalGangs`,
`RiftalRiots`, `RiftalPlots`, `RiftalAnvil`, `RiftalLogo`, `RiftalRares`,
`RiftalWelcome`, `RiftalEnchants` and `RiftalFeedback`, space or comma
separated, and a name outside those thirteen stops the boot. The instance sets `RIFTAL_DB_HOST`
and `RIFTAL_DB_SCHEMA`, which the script writes, for each loaded plugin with a database login, into its
`/data/plugin_data/<Plugin>/config.yml` on every boot, from the configs in
`/opt/riftal/plugin_data`. `release-image.sh` bakes those from the configs the
dev stack uses, and from riftal-game's for Riots, without their whole-line
comments and with the database host and schema blank, and refuses to build over
a source that lacks exactly one `host` and one `schema` line, or that keeps
`riftal_dev` or a non-empty password. The password of Accounts, Effects, Items and each added plugin
but Anvil, Logo and Enchants comes from
`RIFTAL_DB_PASSWORD_<ACCOUNTS|EFFECTS|ITEMS|MINES|RANKS|CELLS|ECONOMY|GANGS|RIOTS|PLOTS|RARES|WELCOME>`, and a missing one stops the
boot before PocketMine starts. Anvil, Logo and Enchants have no login, so they get no
variable and no rendered config. Every boot removes
`/data/plugin_data/RiftalAnvil/config.yml`,
`/data/plugin_data/RiftalEnchants/config.yml` and
`/data/plugin_data/RiftalLogo/config.yml`, so each of the three plugins saves its
phar's own again and the image tag decides their numbers. A `--plugins` or `--data` in `POCKETMINE_ARGS` is
refused. So is a roster that names a dev plugin of `dev-plugins.sh`, or that holds a
plugin which declares such a name or whose name cannot be read. The script prints each roster phar's sha256 as a `roster` line, which
is what the label can be compared with. The instance also sets `INSTANCE_ID`, 1 to
64 bytes, all ASCII, the rule the plugins apply when they enable. A missing,
empty, longer or non-ASCII one stops the boot before anything is written to
`/data`.

Before it writes anything to `/data`, the script also refuses a `/etc/riftal` that
fails `sha256sum -c /opt/riftal/boot/etc-riftal.sha256`, so a file or volume mounted
over the index or over a zone's `level-manifest.json` cannot change what the tag
delivers; a config it would render that does not hold exactly one `  host: ` line and
one `  schema: ` line, since it could not write the instance's values into it; a
`RIFTAL_LEVEL_ZONES` zone the list does not hold; and every finding of
`../images/plugins/level-args.sh` on `RIFTAL_LEVEL_ZONES` and `POCKETMINE_ARGS`. A
file under `/data` that `pocketmine` does not own is not refused: the script names
up to ten in a warning and goes on. `level-args.sh` holds the rule
`instance-levels-check.sh` applies in CI to each instance
definition, so CI and boot read one copy: each value set, non-empty and made of letters,
digits, space and `_ . , : = / @ + -`; each zone matching `[a-z0-9_]+` and listed once;
every `POCKETMINE_ARGS` token one long option, since core stops reading options at the
first token that is not; no `--worlds` token; exactly one `--level-name=<zone>`, never
a bare `--level-name`; and that zone in the list. `instance-levels-check.sh` keeps the
checks that need every definition or the locks: a zone two definitions list and a
zone with no lock. Then, for each listed zone already under `/data/worlds`, it logs
`LEVEL DIFFERS <zone> seeded=<sha|none> tag=<sha>` when the folder's
`level-manifest.json` `content_sha256` is not the tag's, and does not refuse, since a
rollback or a relock leaves the seeded level in place until `LEVEL-REPLACE.md`
runs. It then runs `deliver-world-index.sh` and `seed-levels.sh` from
`/opt/riftal/boot` with no arguments, stopping if either fails, and starts
PocketMine. No variable the script reads skips or weakens any of these steps, and
`RIFTAL_LEVELS_DIR`, `RIFTAL_WORLDS_DIR` or `RIFTAL_SEED_CHOWN` set to any value
stops the boot. An instance's `--level-name` comes from its `POCKETMINE_ARGS`. A
release compose must set no `command:` or `entrypoint:` on a release-image service
and mount nothing at or below `/etc/riftal` or `/opt/riftal`; a mount over
`/opt/riftal/boot` replaces the digest list and the scripts it vouches for.

Core moves `server.log` into `/data/log_archive` each time it reaches 32 MB. The
script keeps the newest ten of those archived logs, about 320 MB, and removes older
ones just before it starts PocketMine and once a day while the instance runs.
`server.log` and any file there that is not a `server.*.log` stay.
`RIFTAL_LOG_PRUNE_SECONDS` changes the interval, as the alpha definition does with
3600, and a value that is not a number above 0 stops the boot before `/data` is
written.

PocketMine starts with `--enable-query=0`, so an instance answers no query. The
server list takes the name and the counts from the RakNet pong and from the
NetherNet answer at `/v1/join`, which core gives whether or not it answers queries.

An instance serves its own mines, under the same tag as every other instance,
through `RIFTAL_MINES_CONFIG`: the path in the container of a file the operator
mounts, which the script renders for RiftalMines in place of the image's. Without
the variable the image's config is rendered. Copy that config out to start from,
edit its `worlds`, `pit` and `doorways`, and mount the result read-only outside
`/etc/riftal` and `/opt/riftal`:

```sh
docker run --rm --entrypoint cat riftal/pocketmine-mp:<tag> \
  /opt/riftal/plugin_data/RiftalMines/config.yml > mines.config.yml
chmod 0644 mines.config.yml
```

```yaml
    environment:
      RIFTAL_MINES_CONFIG: /etc/riftal-instance/mines.config.yml
    volumes:
      - ./mines.config.yml:/etc/riftal-instance/mines.config.yml:ro
```

The variable may sit in the instance's `instance.env` instead. The file itself
does not go in `instances/<id>/`, which holds only `image` and `instance.env`.
The script writes `RIFTAL_DB_HOST` and `RIFTAL_DB_SCHEMA` into it as into the
image's, leaves its whole-line comments out of the rendered file, so a block or
multi-line scalar would lose its lines starting with `#`, and prints
`mines-config <sha256>  <path>`, the hash of the mounted file. A boot without that line
uses the image's config, which is also what an image whose start command does
not read the variable does, so look for it after every deploy and rollback.

The boot is refused, before anything is written to `/data`, when the variable is
set and `RIFTAL_PLUGINS` does not name `RiftalMines`, or when it is empty or does
not name a regular file that `pocketmine` (uid 1000) can read, as with a mount
whose source is missing. It is refused too for the file the boot itself renders,
`/data/plugin_data/RiftalMines/config.yml`; for a file without exactly one
`  host: ` line and one `  schema: ` line, each indented two spaces; for a file
without a top-level `worlds:` and `pit:` key; for one that names `riftal_dev`
outside its comments, `host` line and `schema` line; and for one holding a
password. The plugin takes any other absent top-level key from the config in its phar, so keep
them all: `pit: ~` serves no pit mine and `doorways: ~` no doorway. Nothing
checks `worlds` against `RIFTAL_LEVEL_ZONES`: a seeded zone missing from `worlds`
cannot be mined.

Before all of that, the script runs `/opt/riftal/boot/boot-gate.sh`, the gate the
dev stack runs (`../images/README.md`, Restarts), which counts every start, a
refused one included, and writes only `/tmp`. Under `restart: on-failure` or
`unless-stopped`, three starts each under 120 s apart park the container Up with the gate's
`RIFTAL BOOT LOOP:` line, so a refusal does not restart forever. The image's
`HEALTHCHECK` runs `php /opt/riftal/boot/raknet-ping.php` every 30 s, with a
10 s timeout, 3 retries and a 180 s start period, so a parked container reads
`unhealthy`. `RIFTAL_BOOT_STARTS` is not passed to the gate.

The ping passes only when the RakNet pong answers and
`/tmp/riftal-main-thread-heartbeat` is at most 60 s old. RakLib answers pings on
its own thread, so the pong alone reads a hung main thread as healthy.
`RiftalHeartbeat.php` touches the file every second from a scheduler task, which
runs only while the main thread ticks, so a hung main thread reads `unhealthy`
after the retries (riftal-infra#1106). `restart: on-failure` does not act on
`unhealthy`: the container stays up and the status is for whoever reads it.

`RiftalCapture.php` holds one tick when a backup asks through `/capture/request`
(ADR 015). Without a `/capture` mount it warns and the server runs on, and no
backup of that instance succeeds.

`RiftalNetherNetTimeout.php` gives a NetherNet negotiation 30 s to open its data
channels in place of the 5 s default, so a first join is not lost while the
client asks whether to trust the server (PocketMine-MP#289). It lets one address have
six negotiations unfinished at once. A connection whose data channels are open is
finished and does not count. NetherNet blocks an address that asks for a seventh for
5 minutes, so the number leaves room for several people behind one home connection to
join together. It changes no other setting and does nothing on an instance without
NetherNet.
`images/plugins/nethernet-timeout/selftest.sh` holds it.

`RiftalDifficulty.php` runs every level on normal difficulty from boot, whatever
the level's own data stores, and logs `level <name>: stored difficulty <n>, running
difficulty <n>` for each level as it loads. Core reads a level's difficulty from
that stored value for hunger, natural healing and the join packet, so a
`server.properties` line cannot make a loaded level normal. The plugin sets it in
memory and writes no file; core saves the level's data as it always does.
`images/plugins/difficulty/selftest.sh` holds it.

`RiftalPitTime.php` holds the level whose folder is named `pit` at 12000 of 24000, late
afternoon, whatever time that level stored, and logs `level pit: stored time <n>, held at
12000` as it loads. The sun is then about 12 degrees above the horizon, the sky about 93
percent of noon's brightness and the sunset colour about 44 percent blended, so signs
read and the sky is warm. Core saves a level's time but not that its clock is stopped,
so the plugin stops it on every boot. Core never sends the daylight cycle game rule, so
the plugin also tells a player who joins in the pit, or enters it, to stop their own
cycle, and to start it again on leaving for another level. An instance without a level
named `pit` does nothing. `images/plugins/pit-time/selftest.sh` holds it.

`RiftalDownstreamLimit.php` turns RakLib's per-address packet limit off on
every RakLib interface, because behind the proxy all players share the proxy's
address. It acts only when the instance's service definition passes
`--riftal-downstream=on` (or a `riftal-downstream=on` line in
`server.properties`) and `xbox-auth` is off; otherwise it makes no call and
logs why. No instance sets the option today, and a downstream must publish no
port (spec 016). `images/plugins/downstream-limit/selftest.sh` holds it.

The same plugin lifts core's 5 s bad-packet block, which behind the proxy would
silence every session on the downstream. Under the same opt-in it calls each
RakLib interface's `unblockAddress()` every tick for each address in
`--riftal-downstream-proxies=<ip>[,<ip>...]`, set by the instance's service
definition and never learned from traffic. Unset or empty, it makes no call and
logs why. RakLib logs each call at debug; core shows debug only above its
default `debug.level: 1`, which the alpha definition raises to 2 (`Production
compose`).
`images/plugins/proxy-unblock/selftest.sh` holds it.

`GAME_COMMIT` is the full lowercase 40-character riftal-game sha the phars and
`GRANTS_SQL` were built from, and `GRANTS_SQL` is that commit's `grants.sql`.
`MIGRATIONS_DIR` is that commit's `lib/resources/sql/migrations/`.
The script refuses a `GAME_COMMIT` that is unset or malformed, a `GRANTS_SQL`
that is unset, missing, a directory or empty, and a `MIGRATIONS_DIR` that is not
a directory holding a `.sql` file, and records them in the labels
`org.riftal.game-commit` and `org.riftal.grants-sha256`. The script builds
nothing of riftal-game, so it takes its caller's word that they match the phars.
The file itself is not put in this image: the ops image holds it at
`/opt/riftal/sql/grants.sql`, with the migrations, the host scripts and their
`ops.sha256` (Ops image, below). The script refuses a missing or empty phar by
name, and carries no dev-only plugin.

A release is built with the commands below, which take the plugin sources,
`grants.sql` and the migrations from `$GAME_COMMIT` and then run
`release-image.sh`, so all of them are the commit the `org.riftal.game-commit`
label names. riftal-game commits no `composer.lock`, so the third-party packages
in a phar are what Composer resolves at build time, and `org.riftal.phars` is the
record of the bytes. The phars are built by that commit's `packages.sh` on the
core image `core_image` takes from `../images/core-image.sha`, and go into a
fresh phars directory, `$PHARS`. Run them in bash from the top of the
riftal-infra checkout, with `GAME` a riftal-game clone that holds the commit. The
build needs the network. The dev recipes in `../images/README.md` and
`../images/plugins/instance-only/README.md` use the bare `local-pocketmine-mp`
tag and are not for a release.

```sh
GAME_COMMIT=<full riftal-game sha>
GAME=../riftal-game
(
  set -euo pipefail
  . images/core-image.sh
  core_image
  BUILD=$(mktemp -d) OUT=$(mktemp -d) PHARS=$(mktemp -d)
  # riftal-game folder:phar name release-image.sh requires
  pairs=(custody:RiftalCustody accounts:RiftalAccounts contracts:contracts
    effects:RiftalEffects mines:RiftalMines ranks:RiftalRanks cells:RiftalCells
    economy:RiftalEconomy gangs:RiftalGangs riots:RiftalRiots plots:RiftalPlots
    anvil:RiftalAnvil logo:RiftalLogo items:RiftalItems rares:RiftalRares
    welcome:RiftalWelcome enchants:RiftalEnchants feedback:RiftalFeedback)
  git -C "$GAME" archive "$GAME_COMMIT" lib .github/scripts/packages.sh "${pairs[@]%%:*}" |
    tar -x -C "$BUILD"
  curl -fsSLo "$BUILD/pharynx.phar" \
    https://github.com/SOF3/pharynx/releases/download/0.3.8/pharynx.phar
  echo "de84964df51d595a9d521ee42df010cf6e817b1e5ceef17de6ef884c41b28133  $BUILD/pharynx.phar" | sha256sum -c -
  curl -fsSLo "$BUILD/composer-setup.php" https://getcomposer.org/installer
  docker run --rm -m 2g --cpus 2 --user "$(id -u):$(id -g)" -v "$BUILD:/build" -v "$OUT:/out" \
    -e COMPOSER_ALLOW_SUPERUSER=1 -e HOME=/tmp --entrypoint bash "$CORE_IMAGE" -c '
      set -e
      mkdir -p /tmp/bin
      php /build/composer-setup.php --install-dir=/tmp/bin --filename=composer --quiet
      PATH=/tmp/bin:$PATH bash /build/.github/scripts/packages.sh phar /build /build/pharynx.phar /out
    '
  for pair in "${pairs[@]}"; do
    cp "$OUT/${pair%%:*}.phar" "$PHARS/${pair#*:}.phar"
  done
  GAME_COMMIT="$GAME_COMMIT" GRANTS_SQL="$BUILD/lib/resources/sql/grants.sql" \
    MIGRATIONS_DIR="$BUILD/lib/resources/sql/migrations" deploy/release-image.sh "$PHARS"
)
```

`RIFTAL_PLUGINS` offers Gangs, Riots, Plots, Anvil, Logo and Enchants beside
Mines, Ranks, Cells and Economy.
Gangs, Riots and Plots each have a login (ADR 008, `gangs`, `riots`, `plots`), a
config baked into `/opt/riftal/plugin_data` and a password variable. Anvil, Logo
and Enchants have none of the three, so `start-release.sh` writes nothing into
their data folders; it only removes the Anvil and Enchants `config.yml` there.
The Gangs and Plots configs are the dev stack's, in
`../images/plugins/instance-only/`, as for Mines, Ranks and Economy. The dev stack's
Riots config there holds the `database` section alone, so the release image's is
`../images/release/config/RiftalRiots.config.yml`, a byte-for-byte copy of
riftal-game's `riots/resources/config.yml`. A change to that file in riftal-game is
not picked up here until the copy is replaced by hand, and nothing checks the two
for drift. None of those five has any index handling of its
own: the world index and the pit index reach the plugins that read them through the
deliveries described under the world index above.

The tag is
`<UTC date>-core<7 of the pinned pmmp-core sha>-game<7 of GAME_COMMIT>-infra<7 of the riftal-infra commit>`,
for example `2026-11-10-core971d10b-gamefcf772f-infra4f183d3`, under the name
`riftal/pocketmine-mp` (`RELEASE_IMAGE` overrides it, `RELEASE_DATE` the date).
There is no `latest`. An existing tag is refused rather than rebuilt. The tag
follows every input that changes the image, so a riftal-game-only release on
the same day gets its own tag and two daemons cannot build one tag over
different phars.

The riftal-infra commit is the `HEAD` of the checkout holding the script, the
same checkout the Dockerfile and the core pin are read from. The build is
refused when that checkout is not the top of a git work tree of its own with a
commit (a subdirectory of another repository would name that repository's
commit), when git cannot report its status, or when a tracked file differs from
`HEAD`, since the commit would not describe what was built. Untracked files are
not inputs and do not refuse it. Build from a committed, clean checkout of the
commit being released.

The release image records what it holds in eleven labels: `org.riftal.core-image`,
`org.riftal.phars` (each phar's sha256, and that of `RiftalCapture.php`),
`org.riftal.script-plugins` (each other script plugin's sha256), `org.riftal.game-commit`,
`org.riftal.infra-commit`, `org.riftal.grants-sha256`,
`org.riftal.resource-packs` (each resource pack's sha256),
`org.riftal.world-index-sha256`, `org.riftal.levels`,
`org.riftal.feedback-worker` (the sha256 of the feedback worker's whole tree in
`/opt/riftal/feedback-worker`, `vendor/` included) and
`org.riftal.backup-image`, the id of the same tag's ops image. That id is what
fixes the ops image's bytes, since its base is `ubuntu:24.04`, which floats, and
the tag string alone does not.
Recording the tag in `../instances/<id>/image` is a deploy, and an instance
started from the image runs the image's own phars.

`release-image-selftest.sh` builds one under a `riftal_smoke_` name and checks
the tag and that it changes with the riftal-game and riftal-infra commits, the
refusal of each phar when empty, and of a checkout with no `.git`, with no
commit, inside a `.git` directory, in a subdirectory of a repository, with a
status git cannot report, with a modified tracked file or with a staged new
file, the absence of a `latest` tag and the refusal of an existing tag. It runs
a committed copy of the release files in a temporary repository, from another
repository's directory, so the commit it checks is the one read from beside the
script. It checks each refusal of a plugin config source, and that the twelve
baked configs equal their sources but for comments and a blank host and schema.
In the image it checks each phar byte for byte,
that `/opt/riftal/plugins` holds exactly those files, that they are owned by
root and mode 444, that their directories are root-owned and mode 755, that
`pocketmine` can write none of them, that `/plugins` holds no phar, the Ubuntu
24.04 release file, the `pocketmine` user and the pinned core revision label. It
refuses a malformed `GAME_COMMIT` and a `GRANTS_SQL` that is not a non-empty
file, checks `org.riftal.game-commit`, `org.riftal.infra-commit` and
`org.riftal.grants-sha256` against the inputs and that the image holds no
`grants.sql`. It checks that `RiftalCapture.php` is in the image and in
`org.riftal.phars`, that a checkout where it is missing or empty is refused, and
the healthcheck's command and timings. It checks that a dev plugin added to either
allowlist, one under a release plugin's file name and a file that is no phar are
refused before a build, and that the host deployer's own check reads the image as
clean and names a `DesignBridge.phar` added to it. It bakes two fixture zones from volumes under its own
`riftal_smoke_` prefix, locked against the pinned core image, never the dev
stack's build volumes or the committed locks. In the ops image it checks that
`ops.sha256` lists each source file byte for byte and covers every file under
`/opt/riftal`, that it verifies, that ownership and modes are as above, that the
three labels equal the release image's and the two others match their forms,
that the release image's `org.riftal.backup-image` is the ops image's id, that
its command is `backup-loop.sh`, that it is `ubuntu:24.04`, that an untracked
`deploy/*.md` is not in it, and that `HOST_SCRIPTS` is ADR 045's 13,
`wipe-lib.sh`, `rare-census.sh`, `feedback-report.sh` and `riftal-deploy.sh`. It checks that `/opt/riftal/feedback-worker` holds the tracked
files of `images/feedback-worker` but its tests and self-test, and a `vendor/`
of exactly the packages `composer.lock` names for production, root-owned and
read-only to `pocketmine`, with no test file, key or webhook, that its label is
the hash of that tree, that `worker.php` with no key and no database ends with
its one `died` line and exit 1, and that the image's command is unchanged and
names no worker. It refuses a checkout where `worker.php` is not tracked and one
whose `composer.lock` no longer matches `composer.json`. It refuses a script on neither list or both, a host script missing from the checkout, a
`MIGRATIONS_DIR` without a `.sql` file or with one that cannot be copied, and an
existing ops image tag. It refuses, naming the zone, a lock
with no volume (and leaves none created), a manifest whose `content_sha256` is not
the lock's, a tree that is not its manifest's and a lock built on another core
image, and refuses a locks directory with no lock, each before a build. In the
image it checks that the index, the pit files and the seven boot files equal the
checkout's files byte for byte, that `/etc/riftal/levels` holds exactly the locked zones and
that each hashes to its manifest, that the two labels recording them match, that the digest
list checks and lists the index and each manifest, that everything under
`/etc/riftal` and `/opt/riftal/boot` is root-owned with the modes above, and that
`pocketmine` can write none of it. A pit index that differs from `pit.sha256` is
refused before a build. It needs the pinned core image on the daemon.

`release-start-selftest.sh` builds two tags over stub plugins, sixteen of them as in
`REQUIRED_PHARS`, that differ in version, then boots tag N, N+1 and N on one named `/data` volume and one reused
`/plugins` volume that holds stale copies. Each boot must report the sha256s its
own image's `org.riftal.phars` and `org.riftal.script-plugins` labels name and enable exactly its roster at its
tag's version. It also checks the refusals above, the rendered configs, the pit
files delivered into the Mines, Ranks, Cells and Effects data folders, a boot without them
refused, the warning for a file under `/data` that another user owns, and that the
server's user cannot add a file to `/opt/riftal/plugins`. The tags carry two
zones copied from one level the core image generates into `riftal_smoke_`
volumes of the self-test's own. The first boot, on an empty `/data`, must seed
both with the tag's hashes and deliver the index to the seven plugin folders, the
second must seed nothing and log no `LEVEL DIFFERS`, and a third on a volume whose
seeded zone has another `content_sha256` must boot and log it. Each boot
refusal of the list above must stop the start command with its reason and leave
the `/data` it was given empty: an index or a zone manifest mounted over the
image's, a zone the image lacks, and every unset, empty or bad-character value of
`RIFTAL_LEVEL_ZONES` and `POCKETMINE_ARGS`, a `--level-name` outside the list, two
of them, none, a bare one, a `--worlds` token, a value token before it, a zone
outside `[a-z0-9_]+` and a repeated zone. `RIFTAL_LEVELS_DIR`, `RIFTAL_WORLDS_DIR`
and `RIFTAL_SEED_CHOWN` set to any value, empty included, are refused too, since
`seed-levels.sh` reads them only for `wipe-volumes.sh`. A volume over a zone whose manifest is
the tag's and whose tree is not is refused by `seed-levels.sh` with nothing under
`/data/worlds`. An unset, empty, 65-byte and non-ASCII `INSTANCE_ID` are each
refused with `/data` left empty, and a 64-byte one holding a space passes that
check. A last boot naming Gangs, Riots, Plots, Anvil, Logo, Rares, Welcome and
Enchants must enable all eight, render the configs of all but Anvil, Logo and
Enchants with the
given host and schema and no password, leave Gangs, Riots and Plots holding the
image's own `world_index.json`, with nothing mounted under `/etc/riftal`, remove
the `config.yml` the volume holds for Anvil, Enchants and Logo, among them a Logo one
holding `enabled: false`, while keeping the other file beside each. All twelve rendered configs
then carry the given host and schema and no dev-stack text. It also checks that `RiftalCapture` is enabled on every boot and
that a boot without it is refused, that a boot whose roster names or holds a dev
plugin is refused, that a booted instance reads healthy, that a
refused boot under the production instance's restart policy parks after its third start, reads
`unhealthy` and leaves `/data` empty, and that `RIFTAL_BOOT_STARTS` does not move
the gate's file there. It also holds the restart decision of `unless-stopped` and
the wait for the database (`ROLLOUT.md`, "After a reboot"). `instance-levels-check-selftest.sh` runs unchanged against
the shared `level-args.sh`.

It also compares the Mines config rendered without `RIFTAL_MINES_CONFIG` with the
image's, boots once with the variable and a mounted file with a shorter `worlds`
list, whose comment the rendered file must not carry, checks each refusal of that
variable and that the image's own Mines config, unused then, stops no boot. It asks a
booted instance for its two counts and for a query answer, which only the plain core
image gives, and checks that the newest ten archived logs are left after a boot and
while an instance runs.

### Resource packs

The studio makes the packs: `bbstudio_RP.mcpack` draws the pit's logo cube,
`bbstudio:riftal_cube` (spec 028), `riftal_effects_RP.mcpack` holds the effects
and `riftal_items_RP.mcpack` holds the 19 item icons the server registers (spec 036, pictured in
`docs/glyphs/items_contact.png`), the textures of the two ore blocks it
retextures (spec 035), the icon glyphs the server's text uses
(`font/glyph_E3.png`, U+E300 to E30C, E313 and E320 to E327, each inside rows 3 to 11
and columns 0 to 8 of its cell, pictured with their code points in
`docs/glyphs/glyph_E3_contact.png`, which stops at U+E30B), the sidebar override `ui/scoreboards.json`
(a Pit panel, the logo slot, one rule line, the score column hidden) and the
boss-bar override `ui/hud_screen.json` (a plate behind the goal line) and `ui/server_form.json`,
which raises the client's text box in a form from 100 to 9,000 characters, under the
server's 10,240 byte limit on a form answer, and draws the form screens (below). The image carries
all three, a `.sha256` for each and a `resource_packs.yml` with `force_resources: true`
whose `resource_stack` names them, in `/opt/riftal/resource_packs`, read-only
to `pocketmine`. Each boot runs `stage-resource-pack.sh`, which checks every
pack the stack names against its recorded sha256 and installs the packs and the
yml into `/data/resource_packs`, where PocketMine reads them, so the image tag
decides which packs a client is sent. A client that declines them is refused at
login. The source is `images/plugins/resource_packs/`, and
`images/resource-pack-selftest.sh` pins the list of packs, each header uuid,
the yml and the staging, with no container engine. The dev stack's instance
stages the same files when `RIFTAL_RESOURCE_PACK=on`. Otherwise it boots
without them and removes any pack and `resource_packs.yml` an earlier boot with
`on` left on the volume; `devtools/test-server/rebuild.sh` in riftal-pm sets it
on `riftal-test-instance`. A new studio export of a listed pack replaces the
file, copied byte for byte, and its `.sha256`. The items pack is the exception
where the export lacks the glyph page or the two UI overrides: they stay in the
pack, and the self-test refuses one without them.

The self-test also runs `images/check-icons.py`, a dependency-free port of the
studio's `check-icons.cjs`. It refuses an item icon that is missing, blank, not
16x16 or identical to another, and a glyph drawn outside its band or identical
to another; there is no exemption for an icon meant to repeat. Generated packs
in the self-test keep proving it can fail.

**The form screens.** A form titled exactly `Riftal` is drawn by the pack as the
welcome screen: the whole screen, a picture of the pit shaded to Pit towards the
foot, the logo, the form's text and its two buttons, with no frame, tag or cross
(`docs/design/screens.md` in riftal-pm, section 2.1). The button whose text is
exactly `Show me the way` is gold, the other dark. Every other form keeps the
client's own list form. `ui/server_form.json` sends the list form through
`riftal_router`, which wraps it in one plain panel per claimed title, each with
one simple test, and draws each screen under its own test. The client evaluated a
`not` around an `or`, and around a nested `not`, as if the outer `not` were
missing, which hid the list form for ordinary titles, so
`images/resource-pack-selftest.sh` refuses a `not` group that holds anything but
one plain test. It also refuses a layout whose list form is hidden for a title no
screen claims, or never hidden under a screen, and shows each refusal on a
generated layout.
The pack's screen textures, `ui/server_form.json` and the version are written by
`images/screens-pack/build.py`, one module per screen beside `kit.py`, the art
they share; the welcome picture is `images/screens-pack/pit.png`. Run it on the
committed pack with the next version and it rewrites the pack and its `.sha256`,
the same bytes every time, and it needs only python3. The self-test runs it on a
copy of the committed pack and refuses a pack that differs from the copy in any
member, so a layout or a texture is never edited by hand. The client keeps a pack
by uuid and version, so a changed pack always takes a new version. A pack
built only to be looked at in a client takes a 9.x version, which no release
will use, so a client that cached it never mistakes it for a release.

**The chat Prison Menu key.** `images/screens-pack/chatmenu.py` draws one 77 x 30 key
with the words "Prison Menu" and no icon on the client's chat screen, top right under
the header, that opens the menu in two taps at one place. The first tap presses the
client's own command button (`button.menu_navigation`, `#button_navigation` 7), which
writes `/weather ` in the chat box with no keyboard. A second key lies under it at all
times, so the pointer has hovered it before the first tap and a click with a still
pointer reaches it. It reads "Tap again" in the lit look and sends (`button.send`), and
while the client's weather list is open (`#host_weather_visible`) it takes focus and the
first key, on top, hides. The first key lies well above everything the lower key draws, its
word included, and its plate is opaque, so the lower word does not show through at rest.
The first key takes the first tap alone. `riftal-game`'s welcome plugin takes a
typed `/weather`, with or without words after it, as the Prison Menu; it is not in the
command list. The pack files are the key's two textures, `ui/chat_screen.json`, which
only adds the key to the end of the client's own `chat_screen_content`, and
`ui/host_options_screen.json`, which empties the client's weather list so that it
neither draws nor takes focus and the second key is the only thing to focus. The client's
other command lists are untouched. It sits behind one switch,
`--chat-key` of `build.py`, which is off in the shipped pack: without it the build
is byte for byte the shipped pack, so its version, `.sha256` and release stay as
they are. `build.py <pack> <version> --chat-key --out <path>` builds a second pack
to `<path>`, with its `.sha256` beside it and the committed pack untouched; give it
a 9.x version above the shipped one, so a client fetches it and never mistakes it
for a release, and set it as the stack's pack by hand for a private test. The pack
grows by at most 2048 bytes. `images/resource-pack-selftest.sh` holds the shipped pack
to the switch's position (`CHAT_KEY`, `off`), builds the switched-on pack and checks
its layout, textures, growth and version, shows each refusal on a generated pack, and
checks that building the switched-on pack again without the flag gives the
switched-off pack. Shipping the key is a new pack version built with `--chat-key`
in place and `CHAT_KEY=on` in the self-test, once a real touch phone has opened
the menu with it and the welcome plugin takes `/weather`.
A form whose title starts with the invisible mark `§r§2§r` is the auction house
page (listings), and one that starts with `§r§3§r` is the buy orders page; both
are drawn by `images/screens-pack/auction.py` in one layout, with the captions
that differ chosen by the title (`docs/design/screens.md` in riftal-pm, 2.2). Every
fact a tile or the details box shows is cut out of the button's text by the
widths in `images/screens-pack/fields.py`, which prints `fields.json`: the sending
side's tests read that file, and the self-test refuses one that differs from what
`fields.py` prints, a cut of a tile's text off a field boundary, a variable inside
an array or a control's name (the client fills in none) and a reference to a
control the layout lacks. A title flag, mark `6` of `title_flags` in `fields.json`,
follows the layout's own mark when the list has no tile: the layout then hides the
list window with its scroll bar and the pick-an-item hint. The page is 422 x 224 at
most, with 25 tiles a page.
The buttons of a form come in one order, which `fields.json` prints as
`button_order`: at most 25 tiles, then Go back when there is a page before, then
See more only after a full page of 25, then the three tabs. The client fills in
no variable in a control's name, so the layout holds one literal cell, details
box and navigation button for each index that order allows, and the self-test
refuses a layout whose indexes differ from it.

A form whose title starts with `§r§4§r` is the runes page
(`images/screens-pack/runes.py`, `docs/design/screens.md` 2.3): rows on the
left, the rune with its cost and one gold button on the right. A row's text is
the tile's header and four fields more, `rune_fields` in `fields.json`, with the
button marks starting at byte 390. A box under the rows' boxes reads the first
button, so the rune, its cost and what you have show while nothing is chosen. The
list's rows stand in a stack that skips a row the form does not send, so the
list is as tall as its rows. The value of `l` can hold its own letter ("3 levels"),
so the pack cuts it by position, `cut_after_letter` in `fields.json`; a
subtraction would take the letters out of "levels". The self-test also refuses
a rune row, cell or details box that is not guarded by the row mark. U+E30C is
the runes tablet in the glyph page.

A form whose title starts with `§r§5§r` is the shop chest page
(`docs/design/screens.md` 2.4): the listings page with no tabs, its list at the
top of the panel where the tabs would be. The tab strip has no test on the
title, so the pack would draw a tab sent under mark 5 over the list's first row:
the sending side must send no tab button with it. The title is `§r§5§r` and
`Shop chest`, the tag 98 wide (`title_marks` in `fields.json`); the body, the
tile's fields and the marks are the listings page's, and an empty chest sends no
form. The page shares the listings page's cells, details box and page buttons, so
the self-test refuses a layout where a name a box follows stands on two controls,
since a box finds its toggle by name. The shop chest's toggles are named
`riftal_t<index>s` for that reason.

A form whose title starts with `§r§7§r` is the My items tab of the auction page
(`docs/design/screens.md` 2.2): the listings page with a third tab, and a list of
what is yours in three kinds. The title is `§r§7§r` and `Auction house`; the body,
the tile's fields and the marks are the listings page's, the tabs come last as on
the other two, and an empty list sends mark `6` and body line 3. A kind is told by
its button marks: a stack waiting carries `f`, an order `e`, and a listing neither.
Mark `4` now says the gold button acts, so a tile of yours carries it: the button
reads Take it back on a listing, Cancel order on an order and Collect all on a
stack waiting, on this tab and, for a listing or an order, on the two others. An
order without mark `4` has ended and has no button. The foot of a tile with `e` or
`f` is a white word, Waiting, Buying or Ended, drawn by the pack from the marks,
with no coin, and the price field is left empty there: the cut of field `t` takes
out every `t`, which would spoil "Waiting". The rows from 106 are Price and You get
(the price field and `l`) for a listing, Price each, Wanted (`c`) and, with mark
`4`, Coins held (`l`) for an order, and none for a stack waiting. A server that
still sends the number of its own listing in `l` is read as before: the page shows
nothing of it, and a press on the gold button is its to answer.

The three tabs are a third of a strip as wide as the list's pane, at most 82 each:
66 at a panel 368 wide, 72 at 386, 79 at 407 and 82 at 422 and up, where a 512 x 288
window is. The strip ends 8 before the details box at every panel below the full
one. A label is 6 narrower than its tab, so "Players want" breaks onto two lines
where it would touch the plate. A server that sends two tabs gets the same strip
as before at the full panel.

A form whose title starts with `§r§8§r` is the gang page with three tabs, and one
that starts with `§r§9§r` is the same page without tabs, for a client with no gang
(`images/screens-pack/gang.py`, `docs/design/screens.md` 2.5). The titles are `Gang`
and `Gangs`, with tags 66 and 72 wide and the flag U+E313; the balance badge shows
on both. The list is at 12, 54 under the tabs and 12, 24 without them, and the details
box is at 270, 24, 140 x 188. A row is a button whose text is `gang_fields` of
`fields.json` from byte 0, 447 bytes, then its marks: `1` a row, `6` an item (the
picture at 46, 3 and the row's text from 44, else from 8), `4` a gold button or `d` a
dark button with red words on a Pit plate (the badge's texture, so the words
stand at 5.9:1), `7` a shortfall or `c` a reason, never with a button. The
words of the button, and the reason, are field `act`; a caption or a value leads with
one letter and is cut after it by position, since its words may hold that letter. The
rule and the line under it show only when `val4` is not empty, and not under `7` or
`c`. Under `7`, `cap4` and `val4` are drawn in red where the button would be. Body
line 3 is the sentence for an empty list, drawn only with title flag `6`, and line 4
is the hint, drawn only without it; the other of the two is sent empty, and so is
line 2. The list and the boxes stand once for each title mark, since a box finds its
toggle by name: the toggles are `riftal_g<index>` and `riftal_gp<index>`. The tab
strip is the auction page's and is drawn only for mark `8`; the three tab words are
listed in `gang_tab_words` with their modelled widths, and the self-test refuses a
tab too narrow for one of them at a panel 368 wide. U+E313, a flag with a notched
fly end on a pole, in Bone with a Pit outline, is pictured in `docs/glyphs/glyph_E313_contact.png` beside
U+E302, U+E303 and U+E30C.

A form whose title starts with `§r§a§r` is the price page and one that starts with
`§r§b§r` the count page, both titled `Auction house` with the purse tag, 112 wide
(`images/screens-pack/price.py`, `docs/design/tap.md` 4.1). They draw the gang page's rows,
details box, sentence and hint, with the tabs Lower, Usual and Higher for `§r§a§r` and
none for `§r§b§r`, and the flag `6` for an empty list. The list and the boxes have their own
toggles, `riftal_pa<index>` and `riftal_pb<index>` in radio groups of their own, and tapping
the chosen row again leaves none chosen. While no row is chosen the button carrying mark `2`,
Go back, is drawn dark in the box's button place, under the boxes, which cover it and its
hover when a row is chosen. A box is shown for a chosen row and for no other index: the
node that follows the toggle holds the row guard in the same test.

The auction's listings (`§r§2§r`) draw the stack in the viewer's hand from a button that
carries mark `g` and is the form's last (`images/screens-pack/hand.py`). Its text is a gang
row's: the box shows the small line "In your hand", the picture, the name and sentence, and a
gold button for mark `4` or the reason for mark `c`. It is shown while no tile is chosen. With
no such button the box says how to sell. No other title draws it. A chosen tile's box holds
an input blocker under its body, shown for a tile only, so a tap in a state of the box that has
no button of its own does not reach the hand's button beneath.

A shop chest's page (`§r§5§r`) draws the same hand for its owner, with the gold "Sell this here"
or the reason, under the same boxes. Where the owner has no stack to show, body line 3 is a
hint in the box, drawn from 70 down in up to ten rows of 124, in the place of the page's own
hint, which is then not drawn, and clear of the button place below. The pack tells a third line
from a buyer's two by a period in the body, since every hint the plugin writes is a sentence and
a balance holds commas only. A buyer's page sends no such button and no third line, and its box
says the page's own hint until a tile is chosen. The auction's own sentence, which also reads line 3, is not drawn for a
shop chest. The price page's hint where it is opened from a chest, "Pick a price. Sold from this
chest and in the auction house." and the form that begins "Nobody sells this yet.", is four rows
at most in the hint's box of 124 by 70.

`images/screens-pack/price-samples.json` holds the titles, bodies and button texts of these
pages as riftal-game's lib writes them, printed by `price-samples.php` from a riftal-game
checkout, and names the commit. The self-test draws each through the pack's own visibility
tests and reads which screen claims each title and which controls show.

A form whose title starts with `§r§1§r` is the Prison Menu (`images/screens-pack/menu.py`,
`docs/design/screens.md` 2.6): the panel with a tag "Prison Menu", 103 wide, with the pit
glyph U+E303, the cross, and no balance, body or details box. Each button is a row, 36 high
and one every 38 from 24 down, 12 in from each side and as wide as the panel less 24: 398 at
the full panel, 344 on the smallest window's. The stack takes the form's buttons in order, so a
menu with one owner off closes up. A row is the gang row's text with only `name`, `small` and
`right` filled, then mark `1`, one icon mark and mark `4` where the right-hand word is news and
is drawn white instead of Ash. The icon, 18 x 18 at 9, 9, is found by its mark, never by the
row's place: `a` the purse U+E306, `b` the pennant U+E313, `c` the plot U+E314, `d` the book
U+E30D, `e` the sliders U+E30E. The name stands at 36, 7 in white, the small line at 36, 19 in
Ash, and the right-hand word ends 8 before the row's end at y 19. A press anywhere on a row
answers the form with that row's place, because the row's button holds the form's
`collection_details` binding itself and not only the cell around it. The self-test checks every
control of the pack that sends `button.form_button_click` for that binding, or for the tiles' shape:
a child with a fixed `collection_index`, or in a definition every placement of which is one.
A placement by a factory or a variable is not. U+E314, U+E30D and U+E30E are the only new cells of the
glyph page; no texture is new.

`images/screens-pack/menu-samples.json` holds the title and rows as riftal-game's `MenuRow`
writes them, printed by `menu-samples.php`. The self-test reads each row's icon, colour and
words back out of them with `visible.py`, which evaluates the pack's own tests and cuts, and
measures the longest words against a row of 344.

A form whose title starts with `§r§c§r` is the plot map, titled `Plot` with the plot glyph U+E314
and the balance badge, 61 wide (`images/screens-pack/plot.py`, `docs/design/tap.md` 4.5). The form
sends exactly 25 buttons, north-west first, row by row, each a gang row's text (fields `i` to the
box, marks from byte 447) then mark `1`, the button mark (`4`, `7`, `c` or none), one kind mark and,
on the square the viewer stands on, mark `f`. The grid is 5 by 5 squares of 36 with gaps of 2, 188
square, at 12, 24 and centred in the room beside the details box, so it ends 12 above the foot of a
panel 224 high and the smallest window (376 x 250, panel 368 x 224) shows all of it. Square `i` stands
at column `i % 5`, row `i // 5`. The kind is found by its mark: `a` is the client's own
`textures/blocks/grass_side_carried`, `b` two Lantern bars crossing into a plus (4 higher where mark
`f` puts the word on the square's foot), and `e`, which the pack never reads, stays an empty slot. Mark
`f` draws the words of field `right` on a Pit plate, the badge's texture. Squares are toggles in a
radio group of their own, `riftal_m<index>`, and tapping the chosen one again leaves none chosen.
The box is the gang page's, with its box, rule line, gold button, red "Missing" or reason, and its
hint stands in the box's place while nothing is chosen. The page sends no Go back and no tabs. No
texture or glyph is new.

A viewer who may make a shop chest gets a 26th button after the squares, a gang row carrying mark
`g` and then `4` for the gold "Make a shop chest", or `c` for the reason in its place. The pack draws
it in the details box's button place, under the hint's rows and under the boxes, so it shows while no
square is chosen and a chosen square's own box covers it. A map that sends no such button shows the
25 squares and the hint, with nothing drawn in the button place. The label is 93 wide by the pack's font model, inside the button's 112.

`images/screens-pack/map-samples.json` holds lib's field table, the title, the body, the 25 squares
of `MapSquare::samples()` and the two forms of the 26th button, printed by `map-samples.php` from a
riftal-game checkout, and names the commit. The self-test compares the field table with
`fields.json` field by field, then reads each square's picture, word, box text, button words and
reason back out of the pack with `visible.py` against the bytes lib wrote. It refuses a map that
draws no make button, one drawn for a square's text, one drawn over a chosen square's box, one that
reaches up into the hint, and a label the pack cuts.

**The guide trail.** The dot of the guide trail,
`textures/particle/riftal/trail_step.png` in the effects pack, is Lantern
`#FFC93C` with a `#C98A1B` edge, pictured in `docs/glyphs/trail_step_contact.png`
(before on the left, after on the right). A new studio export must keep it:
violet is kept for rare things.

**The sky.** The items pack ships `textures/environment/clouds.png`, 256 x 256,
every pixel (255,255,255,1), which is the client's own clear-sky value: the
client draws no cloud where the map holds it. Clouds sit at the height of layers
1 and 2, inside the pit, and read from a terrace as a white floor. A new studio
export must keep that file, and no listed pack may describe a block the server
does not register, so the clay kiln stays out of `bbstudio_RP.mcpack`. The
self-test pins both.

**The logo cube.** `bbstudio_RP.mcpack` carries one logo model, the client entity
`bbstudio:riftal_cube` with its geometry, animations, texture and render
controller, and no spawn egg. Its texture is the accepted lighter recolour of the
studio's export, not the export byte for byte: four stone colours are lighter and
every alpha value is the export's. The self-test refuses the pack when any file that
entity names is missing, when its identifier is another, or when a `riftal_logo`
file is still in it. A repack lists the members in name order with the fixed
timestamp 2026-01-01 05:30, mode 0644 and default deflate, which rebuilds the same
bytes.
The pack is numbered 2.x because the studio's own copy of it is numbered 1.x with
the same uuid, and a client that holds a pack with the same uuid and version keeps
its own copy and never downloads the served one.

**The pit's sounds.** `riftal_effects_RP.mcpack` carries the pit's ambience under
`sounds/riftal/pit/`: the hums `riftal.hum.top`, `riftal.hum.mid`, `riftal.hum.low`
and `riftal.hum.cell`, the far sounds `riftal.far.pick`, `riftal.far.chain`,
`riftal.far.iron`, `riftal.far.groan`, `riftal.far.boom` and `riftal.far.stones`
(each kind's files are variations under one id), and `riftal.welcome.join`. All 11
are 2D (`"is3D": false`) in the `ambient` category, so a pass keeps its level while
the player walks. The 16 `.ogg` files are the delivered files, copied byte for byte
and never passed through the studio's build, which changes their loudness. The pack
holds no sound that no definition names, and the self-test refuses one. The old
looping beds `riftal.amb.*`, `riftal.crowd.*` and `riftal.machine.*` are gone with
their files. The pack is 2.1.0. It is numbered 2.x because the studio's own copy of
it is numbered 1.x with the same uuid, and a client that holds a pack with the same uuid and version keeps
its own copy and never downloads the served one. No other pack lists this one as a
dependency. A repack lists the members in name order with the fixed timestamp
2026-01-01 05:30, mode 0644 and default deflate, which rebuilds the same bytes.

**The place icon.** `riftal:place_icon` is the big glyph drawn above a place label
(riftal-game#2471): one upright 1 x 1 block billboard that turns to face the viewer
about the vertical axis, hard pixels, no motion, living 1.25 s so a copy sent every
second never blinks. The game sets the Molang variable `variable.icon` to the
glyph's low byte, 1 pickaxe, 6 purse, 7 rank up, 9 hammer, and the particle reads
the tile of `textures/particle/riftal/place_icon.png` for it. That PNG is a 48 x 12
strip of four 12 x 12 tiles cut from the items pack's `font/glyph_E3` cells, so the
particle does not depend on another pack's texture path resolving. No value draws
the pickaxe and any other draws the hammer. The self-test refuses a pack without
the texture or with an empty tile.

**The logo slot.** The sidebar shows `textures/ui/riftal_logo.png` in a 64 x 16
slot. To swap the logo, replace that file in the pack with a 256 x 64 PNG, hard
edges only (every pixel opaque or clear), then raise the version and write the
new `.sha256`. The self-test pins the size. The logo is the stone cube with its
glowing violet crack and RIFTAL GAMES beside it, and the slot holds both.
`pack_icon.png`, 256 x 256, is the cube alone. Both are the studio's delivered
files, copied byte for byte.

**The version rule.** A pack whose contents change must carry a higher version.
`images/check-pack-version.py`, run by the self-test, compares each committed pack
member by member with the copy at the git base, ignoring only the version fields
of `manifest.json`, and when anything differs requires the header version to be
strictly higher and every module version to equal the header's. The base is the
merge base of `HEAD` and `origin/main`, or `HEAD`'s first parent on a push to
`main`. Without a readable base the self-test fails rather than passes, so a
checkout needs `origin/main` and its history (`git fetch origin main`).

**If the sidebar override does not draw on the client**, ship the pack without
it and with a higher version: put back the one-key `ui/scoreboards.json` of 1.5.0,

```json
{
	"namespace": "scoreboard",
	"scoreboard_sidebar_score": {
		"visible": false
	}
}
```

delete `ui/hud_screen.json`, raise the version and write the new `.sha256`. In
`images/resource-pack-selftest.sh` only the `UI_OVERRIDES` list changes with it:
the `ui/scoreboards.json` line keeps `scoreboard_sidebar_score` alone and the
`ui/hud_screen.json` line goes. The glyph page, the icons and the logo file stay
as they are.

## Ops image

`riftal/backup:<tag>` is built first in the same run, from the same clean
checkout, by `build_ops_image` in `release-image.sh`: the image
`../images/backup/Dockerfile` builds (`ubuntu:24.04` and its MySQL client) plus
the layer `../images/release/Dockerfile.backup`. It runs as root, holds the
client and the scripts, and its command is `backup-loop.sh`, so a one-off
container on it never runs without an explicit command, which replaces that
default. All of it is owned by root,
scripts 0555, other files 0444, directories 0755.

- `/opt/riftal/ops/`, which mirrors this repository's paths: the 17 scripts of
  `HOST_SCRIPTS` (`deploy/backup.sh`, `backup-loop.sh`, `restore.sh`, `wipe.sh`,
  `wipe-volumes.sh`, `wipe-check.sh`, `wipe-lib.sh`, `binlog-check.sh`,
  `custody-alert-check.sh`, `grants-revoke-check.sh`, `write-latency-probe.sh`,
  `write-latency-check.sh`, `rare-census.sh`, `feedback-report.sh`, `riftal-deploy.sh`,
  `migrations/run-migrations.sh` and `images/loads-check.sh`), `deploy/write-latency-probe.php`, every
  `deploy/*.md` that git tracks at the commit (an untracked file is never
  carried), `migrations/README.md`, `images/README.md` and
  `designer/levels/<zone>.lock.json` for every lock.
- `/opt/riftal/sql/migrations/*.sql` from `MIGRATIONS_DIR` and
  `/opt/riftal/sql/grants.sql` from `GRANTS_SQL`.
- `/opt/riftal/ops.sha256`, the `sha256sum` list of every file under
  `/opt/riftal/ops` and `/opt/riftal/sql`, as `<hex>  ops/<path>` and
  `<hex>  sql/<path>`, sorted by path in the C locale. It verifies with
  `cd /opt/riftal && sha256sum -c ops.sha256`.

The labels: `org.riftal.infra-commit`, `org.riftal.game-commit` and
`org.riftal.grants-sha256`, each equal to the release image's, and two of its
own.

- `org.riftal.migrations-sha256` is the sha256 of the `sha256sum` list of the
  files in `/opt/riftal/sql/migrations`, sorted by name in the C locale and named
  without a directory. Recompute it with
  `cd /opt/riftal/sql/migrations && find . -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d' ' -f1`.
- `org.riftal.ops-sha256` is the sha256 of the bytes of `/opt/riftal/ops.sha256`:
  `sha256sum /opt/riftal/ops.sha256`.

Which scripts a host receives is not decided by what is in the checkout. Every
top-level `deploy/*.sh`, `migrations/*.sh` and `images/*.sh` must be on exactly
one of `HOST_SCRIPTS`, which the ops image carries, and `NOT_CARRIED_SCRIPTS`,
which reaches no host: CI self-tests, the proofs, and what runs on the building
daemon. The build fails, naming the script, on a new one that is on neither
list, on one on both, and on a `HOST_SCRIPTS` entry the checkout lacks, so a
script added to one of the three directories is classified in the same change.
Scripts in deeper directories are not governed by the rule.

The self-tests start no container from the ops image's own command, since it
runs `backup.sh` at once. `release-image-selftest.sh` reads the image only
through commands it names. `ops-image-selftest.sh` builds the ops image from
the checkout with `build_ops_image`, the same function the release build calls,
with a fixture migration and grants file and none of the core image or levels,
then runs `selftest.sh`, `restore-selftest.sh` and `../migrations/selftest.sh`
with `OPS_IMAGE` set to it. They then run `backup.sh`, `restore.sh` and
`run-migrations.sh` from `/opt/riftal/ops` in the image, and bind-mount only the
mutants they test over the same path. The migration runner meets the Ubuntu
client in place of `mysql:8`'s. MySQL itself stays `mysql:8`. CI runs the three on the dev image too, so a
script that passes in one and fails in the other shows which side differs.

## Image transfer

`transfer-images.sh` moves the release image (R) and the ops image (B) to a
host with no registry. It is on the not-carried list, because it runs on the
target before B is loaded there. MySQL is not in the archive: the compose runs
it by digest from Docker Hub.

```bash
deploy/transfer-images.sh save <release dir> <R ref> <B ref>
deploy/transfer-images.sh load <release dir>
```

`save` runs on the building daemon and refuses a ref that is untagged or
`latest`, two refs with different tags, a release directory that is not empty,
an image missing any `org.riftal.*` label its kind needs, and a pair that fails
the pair check below. It writes three files to the directory: `images-<tag>.tar`
holding R and B, `record`, and `meta`.

`record` holds exactly three `KEY=VALUE` lines, `R_ID`, `B_ID` and
`ARCHIVE_SHA256`, each 64 lowercase hex digits. `meta` holds `R_REF`, `B_REF`
and `SAVE_STORE`, the building daemon's image store, which is `graphdriver-<driver>`
or `containerd-<driver>`. The ids a daemon reports depend on its store, so the
two daemons must run the same one. `record` is written last.

`load` runs on the target from the copied directory, in this order, and stops at
the first refusal:

1. `record` and `meta` parse, and the directory holds one `.tar`;
2. the archive's sha256 equals `ARCHIVE_SHA256`;
3. the daemon's image store equals `SAVE_STORE`;
4. `docker load`, then R and B each hold the recorded id;
5. every `org.riftal.*` label is read back, and the pair check holds: R's
   `org.riftal.backup-image` is B's id, and B's `infra-commit`, `game-commit`
   and `grants-sha256` equal R's;
6. with `MYSQL_IMAGE=mysql@sha256:<digest>` set to the compose's pin, the
   daemon holds that image and its `RepoDigests` carry the digest.

Steps 1 to 3 run before `docker load`, so a refused archive leaves the target
untouched. A refusal after the load leaves the images loaded and unusable until
the cause is found. `CONTAINER_RUNTIME` names another runtime, as for the checks
above.

`transfer-images-selftest.sh` runs both modes against a fake runtime that keeps
each daemon as a directory, so it needs no daemon and runs before any container
step in CI. It checks each refusal above, and that dropping a pair label from
the script fails it.

## Private registry

ADR 045 left a registry out because it might cost money. The registry is used
only after the owner has checked that the organisation's billing page shows a
zero spending limit and has set the repository variable `RIFTAL_REGISTRY_PUSH`
to `on`. Until then the `push` job of `level-venue.yml` is skipped, and the tar
path above is the way to a host. The tar path stays when the variable is on.

`registry-push.sh` runs only in that `push` job, after the rehearsal has passed,
on the runner that built the images (dispatch with a `runner_label` naming one
runner). It sends R and B to `ghcr.io/riftal-games/riftal-release` and
`ghcr.io/riftal-games/riftal-ops`, tagged with the release tag, and prints a
`REGISTRY RECORD` of the tag and the two digests the registry reports. The
job's own `GITHUB_TOKEN` is the only credential, with `packages: write` on that
job alone, and it reaches docker and curl on stdin. Each package's visibility
is read through the API before its push and after it, and anything but
`private` ends the run: before a push nothing is sent, and after one no record
is printed and the package is not to be pulled. A package that does not exist
yet is first created by a one-file image under the tag `probe`, which has to
read private before a release image follows. The job never fails the run, so a
refused push leaves the images on the runner for `transfer-images.sh`, and no
image is ever attached to a run as an artifact.

On the host, `riftal-deploy.sh fetch <tag> <release digest> <ops digest>` pulls
both by digest with the docker login the owner typed there. It checks that each
image's `RepoDigests` carry its digest and that the two came from one build (the
three pair labels, and R's `org.riftal.backup-image` is B's id), and only then
gives them `riftal/pocketmine-mp:<tag>` and `riftal/backup:<tag>`. It refuses to
move a tag that holds another image and never stops, starts or recreates a
container. `riftal-deploy.sh plan <tag>` reads them from there.

What the owner does once, before the first push:

1. Check that the organisation's billing page shows a zero spending limit, so
   an overage is a refused push and not a bill.
2. Block public packages in the organisation's package settings.
3. Create a read-only packages token and run `docker login ghcr.io` on the host
   as the service user. No agent creates, reads or prints it.
4. Set the repository variable `RIFTAL_REGISTRY_PUSH` to `on`.

The first push creates both packages through the probe. The owner reads the two
packages' visibility on the organisation's packages page before the first pull.

`registry-push-selftest.sh` runs the script against a fake docker and a fake
curl. It checks that a package reading public, internal or unreadable, before
or after its push, fails the run, that the token is on no command line and in no
log, and that the package names are the ones `riftal-deploy.sh` pulls.

## Production compose

`production/compose.yaml` is the launch topology: `mysql`, one release-image
`instance`, `backup` and the ops-profile `migrate`, no proxy. Only the instance
publishes, `19132/udp` (RakNet),
`19132/tcp` (NetherNet signaling) and `19140-19160/udp` (WebRTC media), each on
`${INSTANCE_BIND:-127.0.0.1}`; MySQL has no `ports:` and the instance reaches it
as `mysql` on the compose network. Widening `INSTANCE_BIND` is Nasir's step at
go-live. `instances/alpha/instance.env` names `--transport.name=nethernet,raknet`
and the ICE pair, `RIFTAL_NETHERNET_ICE_PORTS=19140-19140` with
`RIFTAL_NETHERNET_ICE_UDP_MUX=true`. The instance's `environment:` carries
`RIFTAL_NETHERNET_ADVERTISE: ${INSTANCE_ADVERTISE:-127.0.0.1}`, and no address is
committed (`GO-LIVE.md`, step 7).

On every boot `start-release.sh` writes `ice-udp-mux`, `port-range` and
`advertise-addresses` under `transport.nethernet` into `/data/pocketmine.yml`,
starting from core's default when there is none. Every other value is kept, and
comments are not. It refuses to boot when an ICE value is missing, when the pair
is neither `false` with `19140-19160` nor `true` with `19140-19140`, when the
advertise value is set and is not one IPv4 address other than `0.0.0.0`, and
when the file cannot be rewritten with its other values unchanged. With mux on,
every NetherNet connection's media shares port 19140, so the instance's
`--max-players=21` is the limit a player meets: login number 22 is refused with
"Server is full!". The publish stays `19140-19160/udp`, so setting the pair back
to `false` with `19140-19160` and restarting needs no compose change; with mux
off each connection holds one port and 21 is the most one instance takes.
`--debug.level=2` in the same definition makes core write its debug lines. The
compose's `json-file` rotation keeps 10 files of 50 MB, and core's own
`log_archive` takes 32 MB files of which the newest ten are kept at each start
and every hour, since the definition sets `RIFTAL_LOG_PRUNE_SECONDS=3600`.

The port policy also holds the definition to one of those two pairs, an
advertise value that resolves to `127.0.0.1`, and no `--transport.nethernet`
flag. The production lint holds the advertise entry to the exact text above.

- `mysql` runs as `mysql@sha256:<digest>`, the same value `MYSQL_IMAGE` takes in
  `transfer-images.sh load`, never a moving tag.
- `instance` runs the tag recorded in `instances/alpha/image`, which the lint
  compares with the compose, and takes its flags and zones only from
  `instances/alpha/instance.env`, with `--xbox-auth=true`.
- `backup` and `migrate` run `riftal/backup` at the instance's tag. `backup`
  runs `backup-loop.sh` against the instance's volume and is the only writer of
  `riftal-capture`. `migrate` runs only by name, `run --rm migrate`.
- `riftal-mysql`, `riftal-world` and `riftal-sets` are external: create each
  once with `docker volume create`, and `docker compose down -v` cannot remove
  them.
- Secrets come from an env file kept outside the repository and named with
  `--env-file`: `MYSQL_ROOT_PASSWORD`, one `RIFTAL_DB_PASSWORD_<NAME>` for each
  login the instance's roster names, plus `RIFTAL_DB_PASSWORD_ACCOUNTS`,
  `RIFTAL_DB_PASSWORD_EFFECTS`, `RIFTAL_DB_PASSWORD_ITEMS` and
  `RIFTAL_DB_PASSWORD_BACKUP`. An unset one
  stops `docker compose` with its name. `mysql` creates the empty schema, and
  `migrate` fills it and provisions the logins. `GO-LIVE.md` step 6 gives the
  commands for a first bring-up, a set and a restore.

```bash
docker compose --env-file <secrets file> -f deploy/production/compose.yaml up -d
```

CI scans the file with `scan.sh compose`, `ports` and `limits`. `ports` applies
`check_port_policy.py --production`, which refuses a publish on any service but
`instance` and holds the instance to the alpha publisher rules (xbox-auth on,
crash upload off, no dev path, the three publishes on a loopback default), and
`check_production_compose.py`, which refuses a service other than the four, a
`mysql` image that is not a digest, an instance image that is `latest` or differs
from its definition's, an ops image at another tag, `migrate` outside the ops
profile, mounts that would leave no coordinated set on a schedule, an instance
with no stdin, a password in a service it does not belong to, `command:` or
flags set on the instance, a data volume that is not external, and any dev-only
name. `selftest.sh` runs each rule against
the fixture tree `.github/ci-fixtures/good/production/` with one mutation.

The feedback worker is the one service of `deploy/production/feedback.compose.yaml`
(ADR 067), always run together with `compose.yaml`: `-f compose.yaml -f
feedback.compose.yaml`. `check_production_compose.py` picks its closed rule by that
file name: one service on the instance's image, `1000:1000`, the worker's command,
limits, a `stop_grace_period` of 30 seconds, the image's healthcheck off, the
database's host, port, schema and login, `FEEDBACK_STOP_GRACE_SECONDS` at 30 and the
login's password as its only environment, and one read-only bind of the secrets
folder with tmpfs at `/data` and `/plugins`. Beside it, the same lint refuses on
`mysql`, `instance`, `backup` and `migrate` a key outside that service's closed
list (so `extends`, `secrets`, `configs` and `volumes_from`), a top-level key other
than `services` and `volumes`, a volume with `driver_opts` or a driver other than `local`, any host
path as a mount source, `~` and relative paths and a `type: bind` source without
a slash included, that folder, any folder above it, a mount whose source holds a
`$`, any name holding `API_KEY` or `WEBHOOK` (the instance's
`RIFTAL_CUSTODY_WEBHOOK_URL` excepted, ADR 055), and the worker's password by name,
as a reference, in `environment`, `command` or `healthcheck`, on every one of them
but `migrate`. `secrets-check.sh` treats `WEBHOOK` names as credentials with the
same exception and refuses a webhook address written in a compose file. The overlay
has its own `feedback.secrets.env.example`, and `migrate` takes
`RIFTAL_DB_PASSWORD_FEEDBACK` and `RIFTAL_DB_PASSWORD_FEEDBACK_WORKER`, the instance
only the first. When no account of a feedback login's role name exists, that login
is skipped with a line saying so, instead of refused; an account of that name that
is not a locked role is refused. The skip is in `run-migrations.sh`, which runs from
the ops image, so a release built before it still stops at the missing role. For
such a release `migrate` runs with that release's own tree, which is also what
`ROLLOUT.md`, "When a restore is a rollback", step 3, asks for.

## Secrets outside the repository

`deploy/alpha/secrets.env.example` and `deploy/production/secrets.env.example`
name every secret their compose reads, each as `NAME=` with nothing after it, and
say where to put the real file before the first boot: outside any checkout, at
`/etc/riftal/<alpha|production>/secrets.env`, mode 0600, passed with
`docker compose --env-file`. A compose refuses an unset or empty secret with its
name, and `.gitignore` ignores every `*.env` and `*.env.*` except `*.env.example`.

`secrets-check.sh <compose> <example>` holds the two to each other: the example
names exactly the compose's `${NAME:?}` secrets and no value, and a key such as
`*_PASSWORD` or `*_TOKEN` takes only a required interpolation. With
`--named-message` the refusal text must read `NAME is not set`, which the alpha
compose follows. Where `docker compose` is present it also renders the compose
once per secret with that secret unset and once empty, and requires each
refusal to name it. `secrets-selftest.sh` runs the check against fixtures and
against a fake docker that accepts, or refuses without a name.

`history-credential-check.sh` searches every line ever added on every ref, not
the working tree, for a private key, an AWS key id, a GitHub or Slack token, a
URL with a password, and a credential name assigned a literal of 16 or more
characters. It prints the commit and file and never the line. A value with a
throwaway marker (`selftest`, `smoke`, `fake`, `fixture`, `sentinel`,
`placeholder`, `example`, `hunter2`) passes, and so does a line holding a string
from `credential-history-allow.txt`, which gives a reason for each. CI runs it in
the `checks` job on a full clone, after `history-credential-selftest.sh` builds
repositories with a planted, later removed credential and requires each to be
found. A hit means the credential is rotated at its source first.

## Environment

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `MYSQL_HOST` | yes | | Database host, `mysql` in this stack |
| `MYSQL_PORT` | no | `3306` | |
| `MYSQL_USER` | no | `backup` for `backup.sh`, `root` for `restore.sh` | |
| `MYSQL_PASSWORD` | yes | | Read via `MYSQL_PWD` internally, same as `../migrations/run-migrations.sh` |
| `MYSQL_DATABASE` | yes | | `riftal_dev` in the local stack |
| `BACKUP_ROOT` | no | `/backups` | Where backup sets land; must be a volume, never the container's own layer |
| `WORLDS_DIR` | no | `/worlds` | Parent of one subdirectory per world volume |
| `BACKUP_RETENTION` | no | `10` | The newest backup sets kept before pruning |
| `BACKUP_RETENTION_DAYS` | no | `7` | Also keep the newest set of each of this many UTC days, today included; `0` keeps only the newest `BACKUP_RETENTION` |
| `BACKUP_INTERVAL_SECONDS` | no | `21600` | `backup-loop.sh` only |
| `BACKUP_RETRY_SECONDS` | no | `300` | `backup-loop.sh` only: the wait after a failed run, before an early retry |
| `BACKUP_RETRY_MAX` | no | `3` | `backup-loop.sh` only: early retries in a row after a failure, then the loop waits `BACKUP_INTERVAL_SECONDS`; `0` never retries early |
| `PARTIAL_MAX_AGE_MINUTES` | no | `360` | Age past which a leftover `.partial` is swept |
| `LOCK_MAX_AGE_MINUTES` | no | `90` | Age past which a held `.lock` is presumed abandoned and swept |
| `CAPTURE_FENCE_MAX_SECONDS` | no | `1800` | The capture fence's lease, from before the dump until every volume is verified. Must be above `CAPTURE_HOLD_MAX_SECONDS` and at most `3600`, or the run refuses to start |
| `CAPTURE_DIR` | no | `/capture` | Where the capture request is written: the `riftal-capture` volume, read-write here and read-only in every instance |
| `CAPTURE_ACK_TIMEOUT_SECONDS` | no | `60` | How long a held volume has to ack before the run fails |
| `CAPTURE_HOLD_MAX_SECONDS` | no | `900` | The request's lease. Must cover the longest tar, retry included |
| `CAPTURE_TEST_STALL_SECONDS` | no | `0` | Seconds a run stalls between the acks and the tars. Set only by the self-tests and proof runs |
| `CAPTURE_TEST_REQUEST_ID` | no | the run's timestamp | The request id. Set only by the self-tests |
| `FENCE_TEST_STALL_SECONDS` | no | `0` | Seconds a run stalls between its dump and its capture request. Set only by the self-tests |
| `BACKUP_SET` | yes, `restore.sh` only | | Path to the one backup set directory to restore from |
| `ALLOW_UNCAPTURED_SET` | no, `restore.sh` only | | `1` lets `restore.sh` restore a set whose manifest lacks a valid `capture_mode.<volume>:` line for some volume, with a warning. Any other value refuses it |
| `ALLOW_UNFENCED_SET` | no, `restore.sh` only | | `1` lets `restore.sh` restore a set whose manifest has no `capture_fence:` line. Any other value refuses it |
| `WIPE_BACKUP_MAX_AGE_MINUTES` | no, `wipe.sh` only | `60` | Age past which `wipe.sh` refuses its `BACKUP_SET`, read from the manifest's `timestamp:` line. The set is taken with every instance stopped, just before the wipe, so an older one was likely taken while they still wrote |

## Concurrency

`backup.sh` takes an exclusive lock on `$BACKUP_ROOT/.lock` for the duration
of the run, before it touches anything else under `BACKUP_ROOT` (including
the stale-`.partial` sweep above). It builds the lock directory, owner file
included, under its own `$LOCK_DIR.discard.*` name and then renames it to
`.lock`. `rename(2)` is atomic on any POSIX filesystem and refuses to replace
a non-empty directory, so the rename fails while a stamped lock holds
`.lock`. It needs nothing beyond coreutils, unlike `flock`, which is not
installed in every image this script runs in. The owner file is written before the rename,
never after: a lock that existed unstamped, even briefly, could be captured
by a stale-lock sweeper in that gap, leaving both runs failed and an
ownerless lock blocking every run until it ages out (riftal-infra#491). A
second invocation against the same `BACKUP_ROOT`, such as a manual run below
started while the `backup` compose service's scheduled loop is also running,
fails immediately with a loud, logged message rather than waiting or racing,
unless the held lock is stale enough to be swept first (see Stale lock sweep,
above). Two runs against *different* `BACKUP_ROOT` volumes (different
instances, or a manual run pointed at a scratch directory) never contend,
since the lock lives inside `BACKUP_ROOT` itself. If a manual run fails this way, wait for the scheduled
run to finish and try again, or run it against a separate `BACKUP_ROOT`.

## Running it locally, via `wslc`

`selftest.sh` and `restore-selftest.sh` are the real proof and call `docker`
directly, as `../migrations/selftest.sh` does: on the self-hosted CI runner,
and on Nasir's Windows machine under the Docker in the WSL distro that hosts
the CI runners:

```sh
MSYS_NO_PATHCONV=1 wsl -d Ubuntu-26.04 -u runner --exec bash \
  /mnt/c/Users/nasir/riftal-games/riftal-infra/deploy/restore-selftest.sh
```

Each selftest run writes its logs to its own
`mktemp -d` directory and removes it on exit, so concurrent runs on one host
do not clobber each other. One backup run by hand, against the dev
stack's own throwaway data, after `riftal-mysql` is up. It runs in the
`riftal-backup` image, which `mysql:8` cannot stand in for, and mounts
`riftal-capture` read-write, since the run writes its request there. Build the
image once, from `images/backup`, if the stack has not:

```sh
export MSYS_NO_PATHCONV=1
INFRA=C:/Users/nasir/riftal-games/riftal-infra
set -a; . "$INFRA/images/.env"; set +a

timeout 300 wslc build -t riftal-backup "$INFRA/images/backup"

timeout 120 wslc run --rm --network riftal-dev \
  -v "$INFRA/deploy:/deploy:ro" \
  -v riftal-backups:/backups \
  -v riftal-capture:/capture \
  -v riftal-world:/worlds/riftal-world:ro \
  -v riftal-world-b:/worlds/riftal-world-b:ro \
  -e MYSQL_HOST=mysql -e MYSQL_USER=backup -e MYSQL_PASSWORD="$RIFTAL_DB_PASSWORD_BACKUP" \
  -e MYSQL_DATABASE=riftal_dev -e BACKUP_RETENTION="${BACKUP_RETENTION:-10}" \
  riftal-backup bash /deploy/backup.sh
```

An instance running without `RiftalCapture` fails this run after
`CAPTURE_ACK_TIMEOUT_SECONDS`, which is the intended failure.

And the matching restore, naming one backup set directory that run produced
(list `riftal-backups` to find one, or read the loop's own log). Note the
world volumes are mounted read-write here, unlike the backup run above,
because restoring writes into them:

```sh
wslc run --rm --network riftal-dev \
  -v "$INFRA/deploy:/deploy:ro" \
  -v riftal-backups:/backups:ro \
  -v riftal-world:/worlds/riftal-world \
  -v riftal-world-b:/worlds/riftal-world-b \
  -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" \
  -e MYSQL_DATABASE=riftal_dev -e BACKUP_SET=/backups/<timestamp> \
  riftal-backup bash /deploy/restore.sh
```

Wrap either in `timeout 120` when running unattended.
